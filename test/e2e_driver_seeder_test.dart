import 'package:bcrypt/bcrypt.dart';
import 'package:gocity6_backend/testing/e2e_driver_seeder.dart';
import 'package:test/test.dart';

const _localAppData = r'C:\Users\TestUser\AppData\Local';
final _dataDirectory = expectedCity6TestDataDirectory(_localAppData);
const _testListeners = [
  E2eDriverSeedListener(
    address: expectedCity6TestHost,
    port: expectedCity6TestPort,
    processId: 54321,
  ),
];
final _target = E2eDriverSeedTarget(
  host: expectedCity6TestHost,
  port: expectedCity6TestPort,
  database: expectedCity6TestDatabase,
  role: expectedCity6TestRole,
  systemIdentifier: expectedCity6TestSystemIdentifier,
  dataDirectory: _dataDirectory,
);
final _physicalEvidence = E2eDriverSeedPhysicalEvidence(
  serverRunning: true,
  systemIdentifier: expectedCity6TestSystemIdentifier,
  dataDirectory: _dataDirectory,
  postmasterPid: 54321,
  listeners: _testListeners,
);
final _validCredentials = E2eDriverSeedCredentials.valid({
  city6E2eDriverProfiles[0].driverId: _passwordA,
  city6E2eDriverProfiles[1].driverId: _passwordB,
});
final _passwordA = List.filled(40, 'A').join();
final _passwordB = List.filled(40, 'B').join();

void main() {
  group('E2E Driver seeder guards', () {
    test('accepts only the exact approved target', () {
      validateE2eDriverSeedTarget(
        _target,
        expectedDataDirectory: _dataDirectory,
      );
      validateE2eDriverSeedPhysicalEvidence(
        target: _target,
        expectedDataDirectory: _dataDirectory,
        evidence: _physicalEvidence,
      );
      validateE2eDriverSeedDatabaseIdentity(
        const E2eDriverSeedDatabaseIdentity(
          database: 'city6_test',
          role: 'city6_test_runner',
          serverAddress: '127.0.0.1',
          serverPort: 5433,
          systemIdentifier: expectedCity6TestSystemIdentifier,
        ),
      );
    });

    test(
      'rejects incorrect host, port, database, role, system id, or path',
      () {
        final invalidTargets = [
          E2eDriverSeedTarget(
            host: 'localhost',
            port: 5433,
            database: 'city6_test',
            role: 'city6_test_runner',
            systemIdentifier: expectedCity6TestSystemIdentifier,
            dataDirectory: _dataDirectory,
          ),
          E2eDriverSeedTarget(
            host: '127.0.0.1',
            port: 5432,
            database: 'city6_test',
            role: 'city6_test_runner',
            systemIdentifier: expectedCity6TestSystemIdentifier,
            dataDirectory: _dataDirectory,
          ),
          E2eDriverSeedTarget(
            host: '127.0.0.1',
            port: 5433,
            database: 'city6',
            role: 'city6_test_runner',
            systemIdentifier: expectedCity6TestSystemIdentifier,
            dataDirectory: _dataDirectory,
          ),
          E2eDriverSeedTarget(
            host: '127.0.0.1',
            port: 5433,
            database: 'city6_test',
            role: 'city6_app',
            systemIdentifier: expectedCity6TestSystemIdentifier,
            dataDirectory: _dataDirectory,
          ),
          E2eDriverSeedTarget(
            host: '127.0.0.1',
            port: 5433,
            database: 'city6_test',
            role: 'city6_test_runner',
            systemIdentifier: 'wrong-system-id',
            dataDirectory: _dataDirectory,
          ),
          E2eDriverSeedTarget(
            host: '127.0.0.1',
            port: 5433,
            database: 'city6_test',
            role: 'city6_test_runner',
            systemIdentifier: expectedCity6TestSystemIdentifier,
            dataDirectory: r'C:\Temp\unapproved-cluster',
          ),
        ];

        for (final target in invalidTargets) {
          expect(
            () => validateE2eDriverSeedTarget(
              target,
              expectedDataDirectory: _dataDirectory,
            ),
            throwsA(isA<E2eDriverSeedGuardException>()),
          );
        }
      },
    );

    test('rejects production connection identity and listener evidence', () {
      expect(
        () => validateE2eDriverSeedDatabaseIdentity(
          const E2eDriverSeedDatabaseIdentity(
            database: 'city6',
            role: 'city6_app',
            serverAddress: '127.0.0.1',
            serverPort: 5432,
            systemIdentifier: expectedCity6TestSystemIdentifier,
          ),
        ),
        throwsA(isA<E2eDriverSeedGuardException>()),
      );

      expect(
        () => validateE2eDriverSeedDatabaseIdentity(
          const E2eDriverSeedDatabaseIdentity(
            database: 'city6_test',
            role: 'city6_test_runner',
            serverAddress: '127.0.0.1',
            serverPort: 5433,
            systemIdentifier: 'different-cluster',
          ),
        ),
        throwsA(isA<E2eDriverSeedGuardException>()),
      );

      final badEvidence = [
        E2eDriverSeedPhysicalEvidence(
          serverRunning: false,
          systemIdentifier: expectedCity6TestSystemIdentifier,
          dataDirectory: _dataDirectory,
          postmasterPid: 54321,
          listeners: _testListeners,
        ),
        E2eDriverSeedPhysicalEvidence(
          serverRunning: true,
          systemIdentifier: 'wrong',
          dataDirectory: _dataDirectory,
          postmasterPid: 54321,
          listeners: _testListeners,
        ),
        E2eDriverSeedPhysicalEvidence(
          serverRunning: true,
          systemIdentifier: expectedCity6TestSystemIdentifier,
          dataDirectory: _dataDirectory,
          postmasterPid: 54321,
          listeners: [
            E2eDriverSeedListener(
              address: '0.0.0.0',
              port: 5433,
              processId: 54321,
            ),
          ],
        ),
        E2eDriverSeedPhysicalEvidence(
          serverRunning: true,
          systemIdentifier: expectedCity6TestSystemIdentifier,
          dataDirectory: _dataDirectory,
          postmasterPid: 54321,
          listeners: [
            E2eDriverSeedListener(
              address: '127.0.0.1',
              port: 5433,
              processId: 99999,
            ),
          ],
        ),
        E2eDriverSeedPhysicalEvidence(
          serverRunning: true,
          systemIdentifier: expectedCity6TestSystemIdentifier,
          dataDirectory: r'C:\Temp\other',
          postmasterPid: 54321,
          listeners: _testListeners,
        ),
        E2eDriverSeedPhysicalEvidence(
          serverRunning: true,
          systemIdentifier: expectedCity6TestSystemIdentifier,
          dataDirectory: _dataDirectory,
          postmasterPid: 54321,
          listeners: [
            E2eDriverSeedListener(
              address: '127.0.0.1',
              port: 5433,
              processId: 54321,
            ),
            E2eDriverSeedListener(
              address: '127.0.0.1',
              port: 5433,
              processId: 54321,
            ),
          ],
        ),
      ];
      for (final evidence in badEvidence) {
        expect(
          () => validateE2eDriverSeedPhysicalEvidence(
            target: _target,
            expectedDataDirectory: _dataDirectory,
            evidence: evidence,
          ),
          throwsA(isA<E2eDriverSeedGuardException>()),
        );
      }
    });

    test('rejects ambient production DB overrides and credentials', () {
      for (final env in [
        {'CITY6_DB_NAME': 'city6'},
        {'CITY6_DB_PORT': '5432'},
        {'CITY6_DB_USER': 'city6_app'},
        {'CITY6_DB_PASSWORD': 'not-used'},
        {'DATABASE_URL': 'postgresql://production'},
        {'PGPORT': '5432'},
        {'PGPASSWORD': 'not-used'},
      ]) {
        expect(
          () => validateE2eDriverSeedAmbientEnvironment(env),
          throwsA(isA<E2eDriverSeedGuardException>()),
        );
      }
      expect(
        () => validateE2eDriverSeedAmbientEnvironment({
          'CITY6_DB_NAME': 'city6_test',
          'CITY6_DB_PORT': '5433',
          'CITY6_DB_USER': 'city6_test_runner',
          'CITY6_RIDE_STORAGE': 'postgres',
        }),
        returnsNormally,
      );
    });

    test(
      'rejects a missing/incompatible DPAPI store before any transaction',
      () async {
        final missingStoreWithRows = _FakeSeedRepository(
          drivers: [_existingDriver(city6E2eDriverProfiles.first, _passwordA)],
          vehicles: [_existingVehicle(city6E2eDriverProfiles.first)],
        );
        final seeder = E2eDriverSeeder(repository: missingStoreWithRows);

        await expectLater(
          seeder.run(
            target: _target,
            expectedDataDirectory: _dataDirectory,
            physicalEvidence: _physicalEvidence,
            credentials: E2eDriverSeedCredentials.missing(),
            apply: false,
          ),
          throwsA(isA<E2eDriverSeedGuardException>()),
        );
        expect(missingStoreWithRows.transactionCount, 1);

        final invalidStore = _FakeSeedRepository();
        await expectLater(
          E2eDriverSeeder(repository: invalidStore).run(
            target: _target,
            expectedDataDirectory: _dataDirectory,
            physicalEvidence: _physicalEvidence,
            credentials: E2eDriverSeedCredentials.invalid(),
            apply: true,
          ),
          throwsA(isA<E2eDriverSeedGuardException>()),
        );
        expect(invalidStore.transactionCount, 0);
      },
    );

    test(
      'existing Driver IDs remain compatible with penalty reset allowlist',
      () {
        expect(city6E2eDriverProfiles.map((profile) => profile.driverId), [
          'driver-e2e-001',
          'driver-city6-test-2-48966f02-c34b-4c4c-9ca3-f0411d5ea457',
        ]);
        expect(
          city6E2eDriverProfiles.map((profile) => profile.username).toSet(),
          hasLength(2),
        );
        expect(
          city6E2eDriverProfiles.map((profile) => profile.vehicleId).toSet(),
          hasLength(2),
        );
      },
    );
  });

  group('E2E Driver seeder behavior', () {
    test(
      'refuses a replaced DB cluster before acquiring the seed lock',
      () async {
        final repository = _FakeSeedRepository(
          identity: const E2eDriverSeedDatabaseIdentity(
            database: 'city6_test',
            role: 'city6_test_runner',
            serverAddress: '127.0.0.1',
            serverPort: 5433,
            systemIdentifier: 'different-cluster',
          ),
        );

        await expectLater(
          E2eDriverSeeder(repository: repository).run(
            target: _target,
            expectedDataDirectory: _dataDirectory,
            physicalEvidence: _physicalEvidence,
            credentials: _validCredentials,
            apply: true,
          ),
          throwsA(isA<E2eDriverSeedGuardException>()),
        );

        expect(repository.lockCount, 0);
        expect(repository.drivers, isEmpty);
        expect(repository.vehicles, isEmpty);
        expect(repository.rollbackCount, 1);
      },
    );

    test(
      'dry-run verifies target but performs no writes without DPAPI file',
      () async {
        final repository = _FakeSeedRepository();
        final result = await E2eDriverSeeder(repository: repository).run(
          target: _target,
          expectedDataDirectory: _dataDirectory,
          physicalEvidence: _physicalEvidence,
          credentials: E2eDriverSeedCredentials.missing(),
          apply: false,
        );

        expect(repository.lastReadOnly, isTrue);
        expect(result.createdProfiles, 2);
        expect(result.createdVehicles, 2);
        expect(repository.drivers, isEmpty);
        expect(repository.vehicles, isEmpty);
        expect(result.toSafeSummary(), contains('No writes performed.'));
      },
    );

    test(
      'apply refuses missing credentials and does not open transaction',
      () async {
        final repository = _FakeSeedRepository();
        await expectLater(
          E2eDriverSeeder(repository: repository).run(
            target: _target,
            expectedDataDirectory: _dataDirectory,
            physicalEvidence: _physicalEvidence,
            credentials: E2eDriverSeedCredentials.missing(),
            apply: true,
          ),
          throwsA(isA<E2eDriverSeedGuardException>()),
        );
        expect(repository.transactionCount, 0);
      },
    );

    test(
      'creates two active synthetic accounts with unique vehicles',
      () async {
        final repository = _FakeSeedRepository();
        final result = await E2eDriverSeeder(repository: repository).run(
          target: _target,
          expectedDataDirectory: _dataDirectory,
          physicalEvidence: _physicalEvidence,
          credentials: _validCredentials,
          apply: true,
        );

        expect(repository.lastReadOnly, isFalse);
        expect(result.createdProfiles, 2);
        expect(result.createdVehicles, 2);
        expect(repository.drivers, hasLength(2));
        expect(repository.vehicles, hasLength(2));
        for (final profile in city6E2eDriverProfiles) {
          final driver = repository.drivers.singleWhere(
            (row) => row.id == profile.driverId,
          );
          final vehicle = repository.vehicles.singleWhere(
            (row) => row.id == profile.vehicleId,
          );
          expect(driver.username, profile.username);
          expect(driver.isActive, isTrue);
          expect(driver.assignedVehicleId, vehicle.id);
          expect(vehicle.isActive, isTrue);
          expect(
            BCrypt.checkpw(
              _validCredentials.passwordsByDriverId[profile.driverId]!,
              driver.passwordHash,
            ),
            isTrue,
          );
          expect(profile.phone, startsWith('TEST-ONLY-'));
        }
        expect(result.toSafeSummary(), isNot(contains(_passwordA)));
        expect(result.toSafeSummary(), isNot(contains(_passwordB)));
        expect(
          result.toSafeSummary(),
          isNot(contains(repository.drivers.first.passwordHash)),
        );
      },
    );

    test('repeat apply is idempotent and preserves existing hashes', () async {
      final repository = _FakeSeedRepository();
      final seeder = E2eDriverSeeder(repository: repository);
      final first = await seeder.run(
        target: _target,
        expectedDataDirectory: _dataDirectory,
        physicalEvidence: _physicalEvidence,
        credentials: _validCredentials,
        apply: true,
      );
      final savedHashes = repository.drivers
          .map((row) => row.passwordHash)
          .toList();
      final second = await seeder.run(
        target: _target,
        expectedDataDirectory: _dataDirectory,
        physicalEvidence: _physicalEvidence,
        credentials: _validCredentials,
        apply: true,
      );

      expect(first.createdProfiles, 2);
      expect(second.createdProfiles, 0);
      expect(second.existingProfiles, 2);
      expect(repository.drivers, hasLength(2));
      expect(repository.vehicles, hasLength(2));
      expect(repository.drivers.map((row) => row.passwordHash), savedHashes);
      expect(repository.lockCount, 2);
    });

    test(
      'refuses conflicting driver, username, vehicle, or plate records',
      () async {
        final profile = city6E2eDriverProfiles.first;
        final conflicts = [
          _FakeSeedRepository(
            drivers: [
              _existingDriver(profile, _passwordA, username: 'other_username'),
            ],
            vehicles: [_existingVehicle(profile)],
          ),
          _FakeSeedRepository(
            drivers: [_existingDriver(profile, _passwordA)],
            vehicles: [_existingVehicle(profile, plateNumber: 'OTHER-PLATE')],
          ),
          _FakeSeedRepository(vehicles: [_existingVehicle(profile)]),
        ];
        for (var index = 0; index < conflicts.length; index++) {
          final repository = conflicts[index];
          final driversBefore = repository.drivers.length;
          final vehiclesBefore = repository.vehicles.length;
          await expectLater(
            E2eDriverSeeder(repository: repository).run(
              target: _target,
              expectedDataDirectory: _dataDirectory,
              physicalEvidence: _physicalEvidence,
              credentials: _validCredentials,
              apply: true,
            ),
            throwsA(isA<E2eDriverSeedGuardException>()),
          );
          expect(repository.drivers, hasLength(driversBefore));
          expect(repository.vehicles, hasLength(vehiclesBefore));
        }
      },
    );

    test(
      'credentials missing with any matching target row refuses seeding',
      () async {
        final profile = city6E2eDriverProfiles.first;
        final repository = _FakeSeedRepository(
          drivers: [_existingDriver(profile, _passwordA)],
          vehicles: [_existingVehicle(profile)],
        );
        await expectLater(
          E2eDriverSeeder(repository: repository).run(
            target: _target,
            expectedDataDirectory: _dataDirectory,
            physicalEvidence: _physicalEvidence,
            credentials: E2eDriverSeedCredentials.missing(),
            apply: false,
          ),
          throwsA(isA<E2eDriverSeedGuardException>()),
        );
      },
    );

    test('hash or synthetic field mismatch is not overwritten', () async {
      final profile = city6E2eDriverProfiles.first;
      final repository = _FakeSeedRepository(
        drivers: [
          _existingDriver(profile, _passwordA, firstName: 'Unexpected'),
        ],
        vehicles: [_existingVehicle(profile)],
      );
      await expectLater(
        E2eDriverSeeder(repository: repository).run(
          target: _target,
          expectedDataDirectory: _dataDirectory,
          physicalEvidence: _physicalEvidence,
          credentials: _validCredentials,
          apply: true,
        ),
        throwsA(isA<E2eDriverSeedGuardException>()),
      );
      expect(repository.drivers.single.firstName, 'Unexpected');
      expect(repository.vehicles, hasLength(1));
    });

    test(
      'failed second insert rolls back both profile and vehicle pairs',
      () async {
        final repository = _FakeSeedRepository(failOnDriverInsert: 2);
        await expectLater(
          E2eDriverSeeder(repository: repository).run(
            target: _target,
            expectedDataDirectory: _dataDirectory,
            physicalEvidence: _physicalEvidence,
            credentials: _validCredentials,
            apply: true,
          ),
          throwsStateError,
        );
        expect(repository.drivers, isEmpty);
        expect(repository.vehicles, isEmpty);
        expect(repository.rollbackCount, 1);
      },
    );
  });
}

E2eDriverSeedDriverRow _existingDriver(
  E2eDriverProfile profile,
  String password, {
  String? username,
  String? firstName,
}) => E2eDriverSeedDriverRow(
  id: profile.driverId,
  username: username ?? profile.username,
  passwordHash: BCrypt.hashpw(password, BCrypt.gensalt()),
  firstName: firstName ?? profile.firstName,
  lastName: profile.lastName,
  phone: profile.phone,
  isActive: true,
  assignedVehicleId: profile.vehicleId,
);

E2eDriverSeedVehicleRow _existingVehicle(
  E2eDriverProfile profile, {
  String? plateNumber,
}) => E2eDriverSeedVehicleRow(
  id: profile.vehicleId,
  plateNumber: plateNumber ?? profile.plateNumber,
  isActive: true,
);

final class _FakeSeedRepository implements E2eDriverSeedRepository {
  _FakeSeedRepository({
    List<E2eDriverSeedDriverRow> drivers = const [],
    List<E2eDriverSeedVehicleRow> vehicles = const [],
    this.failOnDriverInsert,
    E2eDriverSeedDatabaseIdentity? identity,
  }) : drivers = List.of(drivers),
       vehicles = List.of(vehicles),
       databaseIdentity =
           identity ??
           const E2eDriverSeedDatabaseIdentity(
             database: 'city6_test',
             role: 'city6_test_runner',
             serverAddress: '127.0.0.1',
             serverPort: 5433,
             systemIdentifier: expectedCity6TestSystemIdentifier,
           );

  List<E2eDriverSeedDriverRow> drivers;
  List<E2eDriverSeedVehicleRow> vehicles;
  final int? failOnDriverInsert;
  final E2eDriverSeedDatabaseIdentity databaseIdentity;
  bool? lastReadOnly;
  int transactionCount = 0;
  int rollbackCount = 0;
  int lockCount = 0;

  @override
  Future<T> transaction<T>({
    required bool readOnly,
    required Future<T> Function(E2eDriverSeedTransaction transaction) action,
  }) async {
    transactionCount++;
    lastReadOnly = readOnly;
    final workingDrivers = List<E2eDriverSeedDriverRow>.of(drivers);
    final workingVehicles = List<E2eDriverSeedVehicleRow>.of(vehicles);
    final transaction = _FakeSeedTransaction(
      drivers: workingDrivers,
      vehicles: workingVehicles,
      identity: databaseIdentity,
      failOnDriverInsert: failOnDriverInsert,
      onLock: () => lockCount++,
    );
    try {
      final result = await action(transaction);
      if (!readOnly) {
        drivers = workingDrivers;
        vehicles = workingVehicles;
      }
      return result;
    } on Object {
      rollbackCount++;
      rethrow;
    }
  }
}

final class _FakeSeedTransaction implements E2eDriverSeedTransaction {
  _FakeSeedTransaction({
    required this.drivers,
    required this.vehicles,
    required this.identity,
    required this.failOnDriverInsert,
    required this.onLock,
  });

  final List<E2eDriverSeedDriverRow> drivers;
  final List<E2eDriverSeedVehicleRow> vehicles;
  final E2eDriverSeedDatabaseIdentity identity;
  final int? failOnDriverInsert;
  final void Function() onLock;
  int _driverInsertCount = 0;

  @override
  Future<E2eDriverSeedDatabaseIdentity> readDatabaseIdentity() async =>
      identity;

  @override
  Future<void> verifySchemaAndPrivileges() async {}

  @override
  Future<void> acquireSeedLock() async => onLock();

  @override
  Future<E2eDriverSeedSnapshot> loadTargetSnapshot() async =>
      E2eDriverSeedSnapshot(drivers: drivers, vehicles: vehicles);

  @override
  Future<void> insertVehicle(E2eDriverProfile profile) async {
    vehicles.add(_existingVehicle(profile));
  }

  @override
  Future<void> insertDriver(
    E2eDriverProfile profile,
    String passwordHash,
  ) async {
    _driverInsertCount++;
    if (_driverInsertCount == failOnDriverInsert) {
      throw StateError('synthetic insert failure');
    }
    drivers.add(
      E2eDriverSeedDriverRow(
        id: profile.driverId,
        username: profile.username,
        passwordHash: passwordHash,
        firstName: profile.firstName,
        lastName: profile.lastName,
        phone: profile.phone,
        isActive: true,
        assignedVehicleId: profile.vehicleId,
      ),
    );
  }
}
