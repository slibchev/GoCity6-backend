import 'dart:convert';

import 'package:bcrypt/bcrypt.dart';

const String expectedCity6TestSystemIdentifier = '7707046228970630676';
const int expectedCity6TestPort = 5433;
const String expectedCity6TestHost = '127.0.0.1';
const String expectedCity6TestDatabase = 'city6_test';
const String expectedCity6TestRole = 'city6_test_runner';
const String expectedCity6TestDataDirectoryRelative =
    r'City6\postgresql\city6_test_5433_completed_20261112\data';

String expectedCity6TestDataDirectory(String localAppData) =>
    '$localAppData\\$expectedCity6TestDataDirectoryRelative';

/// Stable test identities used by the existing test-only penalty reset tool.
/// Their usernames and all personal fields are synthetic.
const List<E2eDriverProfile> city6E2eDriverProfiles = [
  E2eDriverProfile(
    driverId: 'driver-e2e-001',
    username: 'CITY6_E2E_DRIVER_1',
    firstName: 'City6 E2E',
    lastName: 'Driver 1',
    phone: 'TEST-ONLY-CITY6-E2E-DRIVER-1',
    vehicleId: 'vehicle-city6-e2e-001',
    plateNumber: 'E2E-CITY6-001',
  ),
  E2eDriverProfile(
    driverId: 'driver-city6-test-2-48966f02-c34b-4c4c-9ca3-f0411d5ea457',
    username: 'CITY6_E2E_DRIVER_2',
    firstName: 'City6 E2E',
    lastName: 'Driver 2',
    phone: 'TEST-ONLY-CITY6-E2E-DRIVER-2',
    vehicleId: 'vehicle-city6-e2e-002',
    plateNumber: 'E2E-CITY6-002',
  ),
];

final class E2eDriverProfile {
  const E2eDriverProfile({
    required this.driverId,
    required this.username,
    required this.firstName,
    required this.lastName,
    required this.phone,
    required this.vehicleId,
    required this.plateNumber,
  });

  final String driverId;
  final String username;
  final String firstName;
  final String lastName;
  final String phone;
  final String vehicleId;
  final String plateNumber;
}

final class E2eDriverSeedTarget {
  const E2eDriverSeedTarget({
    required this.host,
    required this.port,
    required this.database,
    required this.role,
    required this.systemIdentifier,
    required this.dataDirectory,
  });

  final String host;
  final int port;
  final String database;
  final String role;
  final String systemIdentifier;
  final String dataDirectory;
}

final class E2eDriverSeedPhysicalEvidence {
  const E2eDriverSeedPhysicalEvidence({
    required this.serverRunning,
    required this.systemIdentifier,
    required this.dataDirectory,
    required this.postmasterPid,
    required this.listeners,
  });

  final bool serverRunning;
  final String systemIdentifier;
  final String dataDirectory;
  final int postmasterPid;
  final List<E2eDriverSeedListener> listeners;
}

final class E2eDriverSeedListener {
  const E2eDriverSeedListener({
    required this.address,
    required this.port,
    required this.processId,
  });

  final String address;
  final int port;
  final int processId;
}

final class E2eDriverSeedDatabaseIdentity {
  const E2eDriverSeedDatabaseIdentity({
    required this.database,
    required this.role,
    required this.serverAddress,
    required this.serverPort,
    required this.systemIdentifier,
  });

  final String database;
  final String role;
  final String? serverAddress;
  final int? serverPort;
  final String systemIdentifier;
}

enum E2eDriverCredentialStoreState { missing, valid, invalid }

/// Passwords are held in process memory only after the PowerShell DPAPI
/// wrapper has opened the local credential store. The CLI never prints them.
final class E2eDriverSeedCredentials {
  const E2eDriverSeedCredentials._({
    required this.state,
    required this.passwordsByDriverId,
  });

  factory E2eDriverSeedCredentials.missing() =>
      const E2eDriverSeedCredentials._(
        state: E2eDriverCredentialStoreState.missing,
        passwordsByDriverId: {},
      );

  factory E2eDriverSeedCredentials.invalid() =>
      const E2eDriverSeedCredentials._(
        state: E2eDriverCredentialStoreState.invalid,
        passwordsByDriverId: {},
      );

  factory E2eDriverSeedCredentials.valid(
    Map<String, String> passwordsByDriverId,
  ) => E2eDriverSeedCredentials._(
    state: E2eDriverCredentialStoreState.valid,
    passwordsByDriverId: Map.unmodifiable(passwordsByDriverId),
  );

  final E2eDriverCredentialStoreState state;
  final Map<String, String> passwordsByDriverId;

  bool get hasValidBundle {
    if (state != E2eDriverCredentialStoreState.valid ||
        passwordsByDriverId.length != city6E2eDriverProfiles.length) {
      return false;
    }
    for (final profile in city6E2eDriverProfiles) {
      final password = passwordsByDriverId[profile.driverId];
      if (password == null ||
          password.length < 32 ||
          utf8.encode(password).length > 72) {
        return false;
      }
    }
    return passwordsByDriverId.keys.toSet().containsAll(
      city6E2eDriverProfiles.map((profile) => profile.driverId),
    );
  }
}

final class E2eDriverSeedDriverRow {
  const E2eDriverSeedDriverRow({
    required this.id,
    required this.username,
    required this.passwordHash,
    required this.firstName,
    required this.lastName,
    required this.phone,
    required this.isActive,
    required this.assignedVehicleId,
  });

  final String id;
  final String username;
  final String passwordHash;
  final String firstName;
  final String lastName;
  final String phone;
  final bool isActive;
  final String? assignedVehicleId;
}

final class E2eDriverSeedVehicleRow {
  const E2eDriverSeedVehicleRow({
    required this.id,
    required this.plateNumber,
    required this.isActive,
  });

  final String id;
  final String plateNumber;
  final bool isActive;
}

final class E2eDriverSeedSnapshot {
  const E2eDriverSeedSnapshot({required this.drivers, required this.vehicles});

  final List<E2eDriverSeedDriverRow> drivers;
  final List<E2eDriverSeedVehicleRow> vehicles;

  bool get hasAnyTargetRecord => drivers.isNotEmpty || vehicles.isNotEmpty;
}

abstract interface class E2eDriverSeedTransaction {
  Future<E2eDriverSeedDatabaseIdentity> readDatabaseIdentity();
  Future<void> verifySchemaAndPrivileges();
  Future<void> acquireSeedLock();
  Future<E2eDriverSeedSnapshot> loadTargetSnapshot();
  Future<void> insertVehicle(E2eDriverProfile profile);
  Future<void> insertDriver(E2eDriverProfile profile, String passwordHash);
}

abstract interface class E2eDriverSeedRepository {
  Future<T> transaction<T>({
    required bool readOnly,
    required Future<T> Function(E2eDriverSeedTransaction transaction) action,
  });
}

final class E2eDriverSeedResult {
  const E2eDriverSeedResult({
    required this.dryRun,
    required this.createdProfiles,
    required this.createdVehicles,
    required this.existingProfiles,
  });

  final bool dryRun;
  final int createdProfiles;
  final int createdVehicles;
  final int existingProfiles;

  /// Safe for console output: it never includes credentials or password hashes.
  String toSafeSummary() {
    if (dryRun) {
      return 'DRY RUN PASS: would create $createdProfiles synthetic Driver '
          'profiles and $createdVehicles vehicles; '
          '$existingProfiles profiles already consistent. No writes performed.';
    }
    return 'SEED PASS: created $createdProfiles synthetic Driver profiles '
        'and $createdVehicles vehicles; '
        '$existingProfiles profiles were already consistent.';
  }
}

void validateE2eDriverSeedTarget(
  E2eDriverSeedTarget target, {
  required String expectedDataDirectory,
}) {
  if (target.host != expectedCity6TestHost ||
      target.port != expectedCity6TestPort ||
      target.database != expectedCity6TestDatabase ||
      target.role != expectedCity6TestRole ||
      target.systemIdentifier != expectedCity6TestSystemIdentifier ||
      _normalizePath(target.dataDirectory) !=
          _normalizePath(expectedDataDirectory)) {
    throw const E2eDriverSeedGuardException(
      'Target is not the approved isolated CITY6 test cluster.',
    );
  }
}

void validateE2eDriverSeedPhysicalEvidence({
  required E2eDriverSeedTarget target,
  required String expectedDataDirectory,
  required E2eDriverSeedPhysicalEvidence evidence,
}) {
  validateE2eDriverSeedTarget(
    target,
    expectedDataDirectory: expectedDataDirectory,
  );
  if (!evidence.serverRunning ||
      evidence.systemIdentifier != expectedCity6TestSystemIdentifier ||
      _normalizePath(evidence.dataDirectory) !=
          _normalizePath(target.dataDirectory) ||
      evidence.postmasterPid <= 0 ||
      evidence.listeners.length != 1 ||
      evidence.listeners.single.address != expectedCity6TestHost ||
      evidence.listeners.single.port != expectedCity6TestPort ||
      evidence.listeners.single.processId != evidence.postmasterPid) {
    throw const E2eDriverSeedGuardException(
      'Physical PostgreSQL identity or loopback listener does not match the approved test cluster.',
    );
  }
}

void validateE2eDriverSeedDatabaseIdentity(
  E2eDriverSeedDatabaseIdentity identity,
) {
  if (identity.database != expectedCity6TestDatabase ||
      identity.role != expectedCity6TestRole ||
      identity.serverAddress != expectedCity6TestHost ||
      identity.serverPort != expectedCity6TestPort ||
      identity.systemIdentifier != expectedCity6TestSystemIdentifier) {
    throw const E2eDriverSeedGuardException(
      'Connected PostgreSQL database identity does not match the approved test target.',
    );
  }
}

void validateE2eDriverSeedAmbientEnvironment(Map<String, String> environment) {
  final conflictingCity6Settings = <(String, String)>[
    ('CITY6_DB_NAME', expectedCity6TestDatabase),
    ('CITY6_DB_PORT', '$expectedCity6TestPort'),
    ('CITY6_DB_USER', expectedCity6TestRole),
    ('CITY6_RIDE_STORAGE', 'postgres'),
  ];
  for (final (name, expected) in conflictingCity6Settings) {
    final value = environment[name];
    if (value != null && value != expected) {
      throw const E2eDriverSeedGuardException(
        'Conflicting ambient CITY6 database settings are present.',
      );
    }
  }
  for (final name in const [
    'CITY6_DB_PASSWORD',
    'DATABASE_URL',
    'PGHOST',
    'PGPORT',
    'PGDATABASE',
    'PGUSER',
    'PGPASSWORD',
  ]) {
    if (environment[name]?.isNotEmpty ?? false) {
      throw const E2eDriverSeedGuardException(
        'An unrelated database credential or connection override is present.',
      );
    }
  }
}

final class E2eDriverSeeder {
  const E2eDriverSeeder({required this.repository});

  final E2eDriverSeedRepository repository;

  Future<E2eDriverSeedResult> run({
    required E2eDriverSeedTarget target,
    required String expectedDataDirectory,
    required E2eDriverSeedPhysicalEvidence physicalEvidence,
    required E2eDriverSeedCredentials credentials,
    required bool apply,
  }) async {
    validateE2eDriverSeedPhysicalEvidence(
      target: target,
      expectedDataDirectory: expectedDataDirectory,
      evidence: physicalEvidence,
    );
    if (credentials.state == E2eDriverCredentialStoreState.invalid) {
      throw const E2eDriverSeedGuardException(
        'The protected Driver credential store is invalid; refusing to proceed.',
      );
    }
    if (apply && !credentials.hasValidBundle) {
      throw const E2eDriverSeedGuardException(
        'A valid protected Driver credential bundle is required for apply.',
      );
    }

    return repository.transaction<E2eDriverSeedResult>(
      readOnly: !apply,
      action: (transaction) async {
        final identity = await transaction.readDatabaseIdentity();
        validateE2eDriverSeedDatabaseIdentity(identity);
        await transaction.verifySchemaAndPrivileges();
        if (apply) await transaction.acquireSeedLock();

        final snapshot = await transaction.loadTargetSnapshot();
        final plan = _plan(snapshot, credentials);
        if (!apply) {
          return E2eDriverSeedResult(
            dryRun: true,
            createdProfiles: plan.length,
            createdVehicles: plan.length,
            existingProfiles: city6E2eDriverProfiles.length - plan.length,
          );
        }

        for (final profile in plan) {
          await transaction.insertVehicle(profile);
        }
        for (final profile in plan) {
          final password = credentials.passwordsByDriverId[profile.driverId]!;
          final passwordHash = BCrypt.hashpw(
            password,
            BCrypt.gensalt(logRounds: 12),
          );
          await transaction.insertDriver(profile, passwordHash);
        }

        return E2eDriverSeedResult(
          dryRun: false,
          createdProfiles: plan.length,
          createdVehicles: plan.length,
          existingProfiles: city6E2eDriverProfiles.length - plan.length,
        );
      },
    );
  }

  List<E2eDriverProfile> _plan(
    E2eDriverSeedSnapshot snapshot,
    E2eDriverSeedCredentials credentials,
  ) {
    if (credentials.state == E2eDriverCredentialStoreState.missing &&
        snapshot.hasAnyTargetRecord) {
      throw const E2eDriverSeedGuardException(
        'Target records exist but the protected credential store is missing.',
      );
    }
    if (credentials.state == E2eDriverCredentialStoreState.valid &&
        !credentials.hasValidBundle) {
      throw const E2eDriverSeedGuardException(
        'The protected Driver credential bundle is incomplete or incompatible.',
      );
    }

    final missing = <E2eDriverProfile>[];
    for (final profile in city6E2eDriverProfiles) {
      final matchingDrivers = snapshot.drivers
          .where(
            (row) =>
                row.id == profile.driverId ||
                row.username.toLowerCase() == profile.username.toLowerCase() ||
                row.assignedVehicleId == profile.vehicleId,
          )
          .toList();
      final matchingVehicles = snapshot.vehicles
          .where(
            (row) =>
                row.id == profile.vehicleId ||
                row.plateNumber.toLowerCase() ==
                    profile.plateNumber.toLowerCase(),
          )
          .toList();

      if (matchingDrivers.isEmpty && matchingVehicles.isEmpty) {
        missing.add(profile);
        continue;
      }

      if (matchingDrivers.length != 1 || matchingVehicles.length != 1) {
        throw const E2eDriverSeedGuardException(
          'Existing target profile or vehicle records conflict with the E2E seed definition.',
        );
      }

      final driver = matchingDrivers.single;
      final vehicle = matchingVehicles.single;
      final matchesDefinition =
          driver.id == profile.driverId &&
          driver.username == profile.username &&
          driver.firstName == profile.firstName &&
          driver.lastName == profile.lastName &&
          driver.phone == profile.phone &&
          driver.isActive &&
          driver.assignedVehicleId == profile.vehicleId &&
          vehicle.id == profile.vehicleId &&
          vehicle.plateNumber == profile.plateNumber &&
          vehicle.isActive;
      if (!matchesDefinition) {
        throw const E2eDriverSeedGuardException(
          'Existing target profile or vehicle fields do not match the E2E seed definition.',
        );
      }

      if (credentials.state != E2eDriverCredentialStoreState.valid ||
          !credentials.hasValidBundle ||
          !_passwordMatches(
            credentials.passwordsByDriverId[profile.driverId]!,
            driver.passwordHash,
          )) {
        throw const E2eDriverSeedGuardException(
          'Existing profile credentials do not match the protected credential store.',
        );
      }
    }
    return List.unmodifiable(missing);
  }
}

bool _passwordMatches(String password, String passwordHash) {
  try {
    return BCrypt.checkpw(password, passwordHash);
  } on Object {
    return false;
  }
}

String _normalizePath(String value) =>
    value.replaceAll('/', r'\').toLowerCase();

final class E2eDriverSeedGuardException implements Exception {
  const E2eDriverSeedGuardException(this.message);

  final String message;

  @override
  String toString() => message;
}
