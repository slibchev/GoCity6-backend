import 'dart:io';

import 'package:gocity6_backend/testing/e2e_driver_seeder.dart';
import 'package:postgres/postgres.dart';

Future<void> main(List<String> arguments) async {
  final apply = arguments.length == 1 && arguments.single == '--apply';
  final dryRun =
      arguments.isEmpty ||
      (arguments.length == 1 && arguments.single == '--dry-run');
  if (!apply && !dryRun) {
    stderr.writeln('Usage: seed_city6_e2e_drivers.dart [--dry-run|--apply]');
    exitCode = 64;
    return;
  }

  try {
    validateE2eDriverSeedAmbientEnvironment(Platform.environment);
    final physical = await _verifyOriginalTestCluster();
    final target = E2eDriverSeedTarget(
      host: expectedCity6TestHost,
      port: expectedCity6TestPort,
      database: expectedCity6TestDatabase,
      role: expectedCity6TestRole,
      systemIdentifier: expectedCity6TestSystemIdentifier,
      dataDirectory: physical.dataDirectory,
    );

    final databasePassword =
        Platform.environment['CITY6_E2E_SEED_TEST_DB_PASSWORD'];
    if (databasePassword == null || databasePassword.isEmpty) {
      throw const E2eDriverSeedGuardException(
        'The protected test database credential was not provided.',
      );
    }

    final credentialState =
        switch (Platform.environment['CITY6_E2E_SEED_CREDENTIAL_STORE_STATE']) {
          'valid' => E2eDriverCredentialStoreState.valid,
          'missing' || null => E2eDriverCredentialStoreState.missing,
          _ => E2eDriverCredentialStoreState.invalid,
        };
    final credentials = switch (credentialState) {
      E2eDriverCredentialStoreState.valid => E2eDriverSeedCredentials.valid({
        city6E2eDriverProfiles[0].driverId:
            Platform.environment['CITY6_E2E_DRIVER_1_PASSWORD'] ?? '',
        city6E2eDriverProfiles[1].driverId:
            Platform.environment['CITY6_E2E_DRIVER_2_PASSWORD'] ?? '',
      }),
      E2eDriverCredentialStoreState.invalid =>
        E2eDriverSeedCredentials.invalid(),
      E2eDriverCredentialStoreState.missing =>
        E2eDriverSeedCredentials.missing(),
    };

    final connection = await Connection.open(
      Endpoint(
        host: expectedCity6TestHost,
        port: expectedCity6TestPort,
        database: expectedCity6TestDatabase,
        username: expectedCity6TestRole,
        password: databasePassword,
      ),
      settings: const ConnectionSettings(sslMode: SslMode.disable),
    );
    try {
      final seeder = E2eDriverSeeder(
        repository: _PostgresE2eDriverSeedRepository(connection),
      );
      final result = await seeder.run(
        target: target,
        expectedDataDirectory: expectedCity6TestDataDirectory(
          Platform.environment['LOCALAPPDATA']!,
        ),
        physicalEvidence: physical.evidence,
        credentials: credentials,
        apply: apply,
      );
      stdout.writeln(result.toSafeSummary());
    } finally {
      await connection.close();
    }
  } on E2eDriverSeedGuardException catch (error) {
    stderr.writeln('E2E Driver seeder refused: ${error.message}');
    exitCode = 1;
  } on Object catch (error) {
    // Database/provider exception text may include SQL values. Keep output
    // limited to the exception type and never emit passwords or hashes.
    stderr.writeln('E2E Driver seeder failed (${error.runtimeType}).');
    exitCode = 1;
  }
}

Future<_VerifiedPhysicalCluster> _verifyOriginalTestCluster() async {
  if (!Platform.isWindows) {
    throw const E2eDriverSeedGuardException(
      'The approved test cluster guard is supported only on Windows.',
    );
  }
  final localAppData = Platform.environment['LOCALAPPDATA'];
  final programFiles = Platform.environment['ProgramFiles'];
  if (localAppData == null || programFiles == null) {
    throw const E2eDriverSeedGuardException(
      'Required Windows test environment paths are unavailable.',
    );
  }

  final dataDirectory = expectedCity6TestDataDirectory(localAppData);
  final data = Directory(dataDirectory);
  if (!await data.exists()) {
    throw const E2eDriverSeedGuardException(
      'The approved original test cluster data directory is missing.',
    );
  }

  final pgBin = '$programFiles\\PostgreSQL\\18\\bin';
  final control = await Process.run('$pgBin\\pg_controldata.exe', [
    dataDirectory,
  ], runInShell: false);
  if (control.exitCode != 0) {
    throw const E2eDriverSeedGuardException(
      'Could not verify the original test cluster system identifier.',
    );
  }
  final identifierMatch = RegExp(r'Database system identifier:\s*(\d+)')
      .firstMatch('${control.stdout}\n${control.stderr}');
  final systemIdentifier = identifierMatch?.group(1) ?? '';

  final postmasterPidFile = File('$dataDirectory\\postmaster.pid');
  if (!await postmasterPidFile.exists()) {
    throw const E2eDriverSeedGuardException(
      'The original test cluster is not running.',
    );
  }
  final pidLines = await postmasterPidFile.readAsLines();
  final postmasterPid = pidLines.isEmpty ? null : int.tryParse(pidLines.first);
  if (postmasterPid == null || postmasterPid <= 0) {
    throw const E2eDriverSeedGuardException(
      'The original test cluster process identity is invalid.',
    );
  }

  final status = await Process.run('$pgBin\\pg_ctl.exe', [
    'status',
    '-D',
    dataDirectory,
  ], runInShell: false);
  final statusText = '${status.stdout}\n${status.stderr}';
  final normalizedDirectory = dataDirectory.replaceAll('/', '\\').toLowerCase();
  final normalizedStatus = statusText.replaceAll('/', '\\').toLowerCase();
  final serverRunning =
      status.exitCode == 0 &&
      statusText.contains('server is running') &&
      normalizedStatus.contains(normalizedDirectory);

  final netstat = await Process.run('netstat.exe', [
    '-ano',
    '-p',
    'tcp',
  ], runInShell: false);
  if (netstat.exitCode != 0) {
    throw const E2eDriverSeedGuardException(
      'Could not verify the isolated PostgreSQL listener.',
    );
  }
  final listeners = _parsePostgresListeners('${netstat.stdout}');
  final evidence = E2eDriverSeedPhysicalEvidence(
    serverRunning: serverRunning,
    systemIdentifier: systemIdentifier,
    dataDirectory: dataDirectory,
    postmasterPid: postmasterPid,
    listeners: listeners,
  );
  return _VerifiedPhysicalCluster(
    dataDirectory: dataDirectory,
    evidence: evidence,
  );
}

List<E2eDriverSeedListener> _parsePostgresListeners(String netstatOutput) {
  final listeners = <E2eDriverSeedListener>[];
  for (final line in netstatOutput.split(RegExp(r'\r?\n'))) {
    final columns = line.trim().split(RegExp(r'\s+'));
    if (columns.length < 5 ||
        columns[0] != 'TCP' ||
        columns[3] != 'LISTENING' ||
        !columns[1].endsWith(':$expectedCity6TestPort')) {
      continue;
    }
    final pid = int.tryParse(columns[4]);
    if (pid == null) continue;
    final address = columns[1].substring(
      0,
      columns[1].length - ':$expectedCity6TestPort'.length,
    );
    listeners.add(
      E2eDriverSeedListener(
        address: address,
        port: expectedCity6TestPort,
        processId: pid,
      ),
    );
  }
  return List.unmodifiable(listeners);
}

final class _VerifiedPhysicalCluster {
  const _VerifiedPhysicalCluster({
    required this.dataDirectory,
    required this.evidence,
  });

  final String dataDirectory;
  final E2eDriverSeedPhysicalEvidence evidence;
}

final class _PostgresE2eDriverSeedRepository
    implements E2eDriverSeedRepository {
  const _PostgresE2eDriverSeedRepository(this.connection);

  final Connection connection;

  @override
  Future<T> transaction<T>({
    required bool readOnly,
    required Future<T> Function(E2eDriverSeedTransaction transaction) action,
  }) {
    return connection.runTx((session) async {
      if (readOnly) {
        await session.execute('SET TRANSACTION READ ONLY');
      }
      return action(_PostgresE2eDriverSeedTransaction(session));
    });
  }
}

final class _PostgresE2eDriverSeedTransaction
    implements E2eDriverSeedTransaction {
  const _PostgresE2eDriverSeedTransaction(this.session);

  final TxSession session;

  @override
  Future<E2eDriverSeedDatabaseIdentity> readDatabaseIdentity() async {
    final result = await session.execute('''
      SELECT
        current_database() AS database_name,
        current_user AS role_name,
        host(inet_server_addr()) AS server_address,
        inet_server_port() AS server_port,
        (SELECT system_identifier::text
           FROM pg_catalog.pg_control_system()) AS system_identifier
    ''');
    final row = result.first.toColumnMap();
    return E2eDriverSeedDatabaseIdentity(
      database: row['database_name'] as String,
      role: row['role_name'] as String,
      serverAddress: row['server_address'] as String?,
      serverPort: row['server_port'] as int?,
      systemIdentifier: row['system_identifier'] as String,
    );
  }

  @override
  Future<void> verifySchemaAndPrivileges() async {
    final result = await session.execute('''
      SELECT
        to_regclass('public.drivers') IS NOT NULL AS drivers_table,
        to_regclass('public.vehicles') IS NOT NULL AS vehicles_table,
        to_regclass('public.driver_shifts') IS NOT NULL AS shifts_table,
        (SELECT count(*) = 9 FROM information_schema.columns
          WHERE table_schema = 'public' AND table_name = 'drivers'
            AND column_name IN ('id', 'username', 'password_hash',
              'first_name', 'last_name', 'phone', 'is_active', 'created_at',
              'assigned_vehicle_id'))
          AS driver_columns,
        (SELECT count(*) = 3 FROM information_schema.columns
          WHERE table_schema = 'public' AND table_name = 'vehicles'
            AND column_name IN ('id', 'plate_number', 'is_active'))
          AS vehicle_columns,
        to_regclass('public.drivers_username_lower_idx') IS NOT NULL
          AS driver_username_unique_index,
        to_regclass('public.vehicles_plate_number_lower_idx') IS NOT NULL
          AS vehicle_plate_unique_index,
        EXISTS (SELECT 1 FROM pg_constraint
          WHERE conrelid = 'public.drivers'::regclass
            AND confrelid = 'public.vehicles'::regclass
            AND contype = 'f') AS assigned_vehicle_foreign_key,
        EXISTS (SELECT 1 FROM pg_constraint
          WHERE conrelid = 'public.driver_shifts'::regclass
            AND confrelid = 'public.drivers'::regclass
            AND contype = 'f') AS shift_driver_foreign_key,
        EXISTS (SELECT 1 FROM pg_constraint
          WHERE conrelid = 'public.driver_shifts'::regclass
            AND confrelid = 'public.vehicles'::regclass
            AND contype = 'f') AS shift_vehicle_foreign_key,
        has_table_privilege(current_user, 'public.drivers', 'SELECT')
          AND has_table_privilege(current_user, 'public.drivers', 'INSERT')
          AS driver_permissions,
        has_table_privilege(current_user, 'public.vehicles', 'SELECT')
          AND has_table_privilege(current_user, 'public.vehicles', 'INSERT')
          AS vehicle_permissions
    ''');
    final row = result.first.toColumnMap();
    final checks = [
      'drivers_table',
      'vehicles_table',
      'shifts_table',
      'driver_columns',
      'vehicle_columns',
      'driver_username_unique_index',
      'vehicle_plate_unique_index',
      'assigned_vehicle_foreign_key',
      'shift_driver_foreign_key',
      'shift_vehicle_foreign_key',
      'driver_permissions',
      'vehicle_permissions',
    ];
    if (checks.any((name) => row[name] != true)) {
      throw const E2eDriverSeedGuardException(
        'Required test schema, uniqueness constraints, or role privileges are unavailable.',
      );
    }
  }

  @override
  Future<void> acquireSeedLock() async {
    await session.execute('SELECT pg_advisory_xact_lock(210062, 1)');
  }

  @override
  Future<E2eDriverSeedSnapshot> loadTargetSnapshot() async {
    final profiles = city6E2eDriverProfiles;
    final driverRows = await session.execute(
      Sql.named('''
        SELECT
          id, username, password_hash, first_name, last_name, phone,
          is_active, assigned_vehicle_id
        FROM drivers
        WHERE id = ANY(@driverIds::text[])
          OR LOWER(username) = ANY(@usernames::text[])
          OR assigned_vehicle_id = ANY(@vehicleIds::text[])
      '''),
      parameters: {
        'driverIds': profiles.map((profile) => profile.driverId).toList(),
        'usernames': profiles
            .map((profile) => profile.username.toLowerCase())
            .toList(),
        'vehicleIds': profiles.map((profile) => profile.vehicleId).toList(),
      },
    );
    final vehicleRows = await session.execute(
      Sql.named('''
        SELECT id, plate_number, is_active
        FROM vehicles
        WHERE id = ANY(@vehicleIds::text[])
          OR LOWER(plate_number) = ANY(@plates::text[])
      '''),
      parameters: {
        'vehicleIds': profiles.map((profile) => profile.vehicleId).toList(),
        'plates': profiles
            .map((profile) => profile.plateNumber.toLowerCase())
            .toList(),
      },
    );
    return E2eDriverSeedSnapshot(
      drivers: driverRows.map((row) {
        final values = row.toColumnMap();
        return E2eDriverSeedDriverRow(
          id: values['id'] as String,
          username: values['username'] as String,
          passwordHash: values['password_hash'] as String,
          firstName: values['first_name'] as String,
          lastName: values['last_name'] as String,
          phone: values['phone'] as String,
          isActive: values['is_active'] as bool,
          assignedVehicleId: values['assigned_vehicle_id'] as String?,
        );
      }).toList(),
      vehicles: vehicleRows.map((row) {
        final values = row.toColumnMap();
        return E2eDriverSeedVehicleRow(
          id: values['id'] as String,
          plateNumber: values['plate_number'] as String,
          isActive: values['is_active'] as bool,
        );
      }).toList(),
    );
  }

  @override
  Future<void> insertVehicle(E2eDriverProfile profile) async {
    await session.execute(
      Sql.named('''
        INSERT INTO vehicles (id, plate_number, is_active, created_at)
        VALUES (@id, @plateNumber, TRUE, clock_timestamp())
      '''),
      parameters: {'id': profile.vehicleId, 'plateNumber': profile.plateNumber},
    );
  }

  @override
  Future<void> insertDriver(
    E2eDriverProfile profile,
    String passwordHash,
  ) async {
    await session.execute(
      Sql.named('''
        INSERT INTO drivers (
          id, username, password_hash, first_name, last_name, phone,
          is_active, created_at, assigned_vehicle_id
        ) VALUES (
          @id, @username, @passwordHash, @firstName, @lastName, @phone,
          TRUE, clock_timestamp(), @vehicleId
        )
      '''),
      parameters: {
        'id': profile.driverId,
        'username': profile.username,
        'passwordHash': passwordHash,
        'firstName': profile.firstName,
        'lastName': profile.lastName,
        'phone': profile.phone,
        'vehicleId': profile.vehicleId,
      },
    );
  }
}
