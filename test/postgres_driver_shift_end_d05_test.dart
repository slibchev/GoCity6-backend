import 'dart:async';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'package:gocity6_backend/dispatch/atomic_waiting_ride_acceptance_repository.dart';
import 'package:gocity6_backend/dispatch/driver_shift_repository.dart';
import 'package:gocity6_backend/dispatch/postgres_atomic_waiting_ride_acceptance_repository.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_shift_repository.dart';

const _expectedSystemIdentifier = '7707046228970630676';

void main() {
  final config = _TestDatabaseConfig.fromEnvironment();
  if (config == null) {
    final anyTestDbSetting = Platform.environment.keys.any(
      (key) => key.startsWith('CITY6_TEST_DB_'),
    );
    if (anyTestDbSetting) {
      test(
        'D-05 PostgreSQL regressions refuse unapproved database settings',
        () => fail(
          'Refusing PostgreSQL writes: test database settings must identify '
          '127.0.0.1:5433/city6_test as city6_test_runner and include the '
          'approved system identifier.',
        ),
      );
    } else {
      test(
        'D-05 PostgreSQL regressions require an explicitly verified isolated cluster',
        () {},
        skip:
            'No explicit isolated-test database settings; no connection made.',
      );
    }
    return;
  }

  for (final status in ['accepted', 'driverArriving', 'inProgress']) {
    test(
      'D-05 blocks End Shift for $status rides without state changes',
      () async {
        final db = await _openVerifiedConnection(config);
        _DriverFixture? fixture;
        try {
          fixture = await _createDriverFixture(db);
          final rideId = await _insertAssignedRide(db, fixture, status: status);
          fixture.rideIds.add(rideId);
          await _setQueueAvailability(db, fixture, 'busy');

          final before = await _snapshotOperationalState(db, fixture);
          await expectLater(
            PostgresDriverShiftRepository(database: db).endShift(
              shiftId: fixture.shiftId,
              endedAt: DateTime.now().toUtc(),
            ),
            throwsA(
              isA<DriverShiftEndConflictException>().having(
                (error) => error.conflict,
                'conflict',
                DriverShiftEndConflict.activeRide,
              ),
            ),
          );
          expect(await _snapshotOperationalState(db, fixture), before);
        } finally {
          if (fixture != null) await _deleteDriverFixture(db, fixture);
          await db.close();
        }
      },
    );
  }

  test('D-05 preserves an active ride and its reserved next ride', () async {
    final db = await _openVerifiedConnection(config);
    _DriverFixture? fixture;
    try {
      fixture = await _createDriverFixture(db);
      final currentRideId = await _insertAssignedRide(
        db,
        fixture,
        status: 'inProgress',
      );
      fixture.rideIds.add(currentRideId);
      await _setQueueAvailability(db, fixture, 'busy');

      final reservedRideId = await _insertUnassignedRide(
        db,
        status: 'reserved',
      );
      fixture.rideIds.add(reservedRideId);
      final reservationId = 'd05-reservation-${const Uuid().v4()}';
      fixture.reservationIds.add(reservationId);
      await db.execute(
        Sql.named('''
          INSERT INTO ride_reservations (
            id, ride_id, driver_id, vehicle_id, shift_id, reserved_at
          ) VALUES (
            @id, @rideId, @driverId, @vehicleId, @shiftId, @now
          )
        '''),
        parameters: {
          'id': reservationId,
          'rideId': reservedRideId,
          'driverId': fixture.driverId,
          'vehicleId': fixture.vehicleId,
          'shiftId': fixture.shiftId,
          'now': DateTime.now().toUtc(),
        },
      );

      final before = await _snapshotOperationalState(db, fixture);
      await expectLater(
        PostgresDriverShiftRepository(
          database: db,
        ).endShift(shiftId: fixture.shiftId, endedAt: DateTime.now().toUtc()),
        throwsA(
          isA<DriverShiftEndConflictException>().having(
            (error) => error.conflict,
            'conflict',
            DriverShiftEndConflict.activeRide,
          ),
        ),
      );
      expect(await _snapshotOperationalState(db, fixture), before);
    } finally {
      if (fixture != null) await _deleteDriverFixture(db, fixture);
      await db.close();
    }
  });

  test('standalone reservation keeps existing End Shift behavior', () async {
    final db = await _openVerifiedConnection(config);
    _DriverFixture? fixture;
    try {
      fixture = await _createDriverFixture(db);
      final reservedRideId = await _insertUnassignedRide(
        db,
        status: 'reserved',
      );
      fixture.rideIds.add(reservedRideId);
      final reservationId = 'd05-reservation-${const Uuid().v4()}';
      fixture.reservationIds.add(reservationId);
      await db.execute(
        Sql.named('''
          INSERT INTO ride_reservations (
            id, ride_id, driver_id, vehicle_id, shift_id, reserved_at
          ) VALUES (
            @id, @rideId, @driverId, @vehicleId, @shiftId, @now
          )
        '''),
        parameters: {
          'id': reservationId,
          'rideId': reservedRideId,
          'driverId': fixture.driverId,
          'vehicleId': fixture.vehicleId,
          'shiftId': fixture.shiftId,
          'now': DateTime.now().toUtc(),
        },
      );

      await PostgresDriverShiftRepository(database: db)
          .endShift(shiftId: fixture.shiftId, endedAt: DateTime.now().toUtc());

      final shift = await db.execute(
        Sql.named('SELECT ended_at FROM driver_shifts WHERE id = @id'),
        parameters: {'id': fixture.shiftId},
      );
      final queue = await db.execute(
        Sql.named('SELECT 1 FROM driver_queue_states WHERE shift_id = @id'),
        parameters: {'id': fixture.shiftId},
      );
      final reservedRide = await db.execute(
        Sql.named('SELECT status FROM rides WHERE id = @id'),
        parameters: {'id': reservedRideId},
      );
      final reservation = await db.execute(
        Sql.named('SELECT ended_at FROM ride_reservations WHERE id = @id'),
        parameters: {'id': reservationId},
      );

      expect(shift.single[0], isNotNull);
      expect(queue, isEmpty);
      expect(reservedRide.single[0], 'reserved');
      expect(reservation.single[0], isNull);
    } finally {
      if (fixture != null) await _deleteDriverFixture(db, fixture);
      await db.close();
    }
  });

  test(
    'pending offer and pending break End Shift behavior is unchanged',
    () async {
      final db = await _openVerifiedConnection(config);
      _DriverFixture? fixture;
      try {
        fixture = await _createDriverFixture(db);
        await db.execute(
          Sql.named('''
          UPDATE driver_queue_states
          SET has_pending_offer = TRUE
          WHERE shift_id = @shiftId
        '''),
          parameters: {'shiftId': fixture.shiftId},
        );
        final pendingOfferBefore = await _snapshotOperationalState(db, fixture);
        await expectLater(
          PostgresDriverShiftRepository(
            database: db,
          ).endShift(shiftId: fixture.shiftId, endedAt: DateTime.now().toUtc()),
          throwsA(isA<StateError>()),
        );
        expect(
          await _snapshotOperationalState(db, fixture),
          pendingOfferBefore,
        );

        await db.execute(
          Sql.named('''
          INSERT INTO driver_break_requests (
            request_id, shift_id, break_kind, status, requested_at
          ) VALUES (@requestId, @shiftId, 'short', 'pending', @now)
        '''),
          parameters: {
            'requestId': fixture.breakRequestId,
            'shiftId': fixture.shiftId,
            'now': DateTime.now().toUtc(),
          },
        );
        await db.execute(
          Sql.named('''
          UPDATE driver_queue_states
          SET has_pending_offer = FALSE,
              availability = 'busy',
              pending_break_kind = 'short',
              pending_break_request_id = @requestId
          WHERE shift_id = @shiftId
        '''),
          parameters: {
            'shiftId': fixture.shiftId,
            'requestId': fixture.breakRequestId,
          },
        );
        final pendingBreakBefore = await _snapshotOperationalState(db, fixture);
        await expectLater(
          PostgresDriverShiftRepository(
            database: db,
          ).endShift(shiftId: fixture.shiftId, endedAt: DateTime.now().toUtc()),
          throwsA(
            isA<DriverShiftEndConflictException>().having(
              (error) => error.conflict,
              'conflict',
              DriverShiftEndConflict.pendingBreakScheduled,
            ),
          ),
        );
        expect(
          await _snapshotOperationalState(db, fixture),
          pendingBreakBefore,
        );
      } finally {
        if (fixture != null) await _deleteDriverFixture(db, fixture);
        await db.close();
      }
    },
  );

  test('acceptance and End Shift serialize in either lock order', () async {
    await _runShiftAcceptanceRace(config, acceptanceFirst: true);
    await _runShiftAcceptanceRace(config, acceptanceFirst: false);
  });
}

Future<void> _runShiftAcceptanceRace(
  _TestDatabaseConfig config, {
  required bool acceptanceFirst,
}) async {
  final setupDb = await _openVerifiedConnection(config);
  final blockerDb = await _openVerifiedConnection(config);
  final acceptanceDb = await _openVerifiedConnection(config);
  final endShiftDb = await _openVerifiedConnection(config);
  final observerDb = await _openVerifiedConnection(config);
  _DriverFixture? fixture;
  final lockAcquired = Completer<void>();
  final releaseBlocker = Completer<void>();
  Future<void>? blockerTransaction;
  Future<String>? acceptanceAttempt;
  Future<String>? endShiftAttempt;

  try {
    fixture = await _createDriverFixture(setupDb);
    final rideId = await _insertUnassignedRide(
      setupDb,
      status: 'waitingForVehicle',
    );
    fixture.rideIds.add(rideId);

    blockerTransaction = blockerDb.runTx((transaction) async {
      final lockedRows = await transaction.execute(
        Sql.named('''
          SELECT s.id
          FROM driver_shifts s
          JOIN driver_queue_states q ON q.shift_id = s.id
          WHERE s.id = @shiftId AND s.ended_at IS NULL
          FOR UPDATE OF s, q
        '''),
        parameters: {'shiftId': fixture!.shiftId},
      );
      if (lockedRows.isEmpty) {
        throw StateError('Could not lock the synthetic active shift.');
      }
      lockAcquired.complete();
      await releaseBlocker.future;
    });
    await lockAcquired.future.timeout(const Duration(seconds: 5));

    final acceptance = PostgresAtomicWaitingRideAcceptanceRepository(
      database: acceptanceDb,
    );
    final shiftRepository = PostgresDriverShiftRepository(database: endShiftDb);
    final acceptancePid = await _backendPid(acceptanceDb);
    final endShiftPid = await _backendPid(endShiftDb);

    Future<String> attemptAcceptance() async {
      try {
        await acceptance.acceptWaitingRide(
          rideId: rideId,
          driverId: fixture!.driverId,
        );
        return 'accepted';
      } on AtomicWaitingRideAcceptanceConflictException catch (error) {
        return 'conflict:${error.conflict.name}';
      }
    }

    Future<String> attemptEndShift() async {
      try {
        await shiftRepository.endShift(
          shiftId: fixture!.shiftId,
          endedAt: DateTime.now().toUtc(),
        );
        return 'ended';
      } on DriverShiftEndConflictException catch (error) {
        return 'conflict:${error.conflict.name}';
      }
    }

    if (acceptanceFirst) {
      acceptanceAttempt = attemptAcceptance();
      await _waitForLockWait(observerDb, acceptancePid);
      endShiftAttempt = attemptEndShift();
      await _waitForLockWait(observerDb, endShiftPid);
    } else {
      endShiftAttempt = attemptEndShift();
      await _waitForLockWait(observerDb, endShiftPid);
      acceptanceAttempt = attemptAcceptance();
      await _waitForLockWait(observerDb, acceptancePid);
    }

    releaseBlocker.complete();
    await blockerTransaction.timeout(const Duration(seconds: 10));
    final acceptanceResult = await acceptanceAttempt.timeout(
      const Duration(seconds: 10),
    );
    final endShiftResult = await endShiftAttempt.timeout(
      const Duration(seconds: 10),
    );

    if (acceptanceFirst) {
      expect(acceptanceResult, 'accepted');
      expect(endShiftResult, 'conflict:activeRide');
      final finalState = await setupDb.execute(
        Sql.named('''
          SELECT r.status, s.ended_at, q.availability
          FROM rides r
          JOIN driver_shifts s ON s.driver_id = r.assigned_driver_id
          JOIN driver_queue_states q ON q.shift_id = s.id
          WHERE r.id = @rideId
        '''),
        parameters: {'rideId': rideId},
      );
      expect(finalState.single.toColumnMap(), {
        'status': 'accepted',
        'ended_at': null,
        'availability': 'busy',
      });
    } else {
      expect(endShiftResult, 'ended');
      expect(acceptanceResult, 'conflict:activeShiftNotFound');
      final finalState = await setupDb.execute(
        Sql.named('''
          SELECT r.status, r.assigned_driver_id, s.ended_at
          FROM rides r
          JOIN driver_shifts s ON s.driver_id = @driverId
          WHERE r.id = @rideId AND s.id = @shiftId
        '''),
        parameters: {
          'rideId': rideId,
          'driverId': fixture.driverId,
          'shiftId': fixture.shiftId,
        },
      );
      final finalRow = finalState.single.toColumnMap();
      expect(finalRow['status'], 'waitingForVehicle');
      expect(finalRow['assigned_driver_id'], isNull);
      expect(finalRow['ended_at'], isNotNull);
    }
  } finally {
    if (!releaseBlocker.isCompleted) releaseBlocker.complete();
    if (blockerTransaction != null) {
      try {
        await blockerTransaction.timeout(const Duration(seconds: 10));
      } catch (_) {
        // The original test failure is more useful; closing the connection
        // below rolls back any remaining blocker transaction.
      }
    }
    for (final attempt in [acceptanceAttempt, endShiftAttempt]) {
      if (attempt != null) {
        try {
          await attempt.timeout(const Duration(seconds: 10));
        } catch (_) {
          // Keep cleanup best-effort and limited to this test's unique IDs.
        }
      }
    }
    if (fixture != null) await _deleteDriverFixture(setupDb, fixture);
    await observerDb.close();
    await endShiftDb.close();
    await acceptanceDb.close();
    await blockerDb.close();
    await setupDb.close();
  }
}

Future<void> _waitForLockWait(Connection observer, int processId) async {
  for (var attempt = 0; attempt < 250; attempt++) {
    final result = await observer.execute(
      Sql.named('''
        SELECT wait_event_type
        FROM pg_stat_activity
        WHERE pid = @processId
      '''),
      parameters: {'processId': processId},
    );
    if (result.isNotEmpty && result.single[0] == 'Lock') return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('A database operation did not reach the expected row-lock wait.');
}

Future<int> _backendPid(Connection db) async {
  final result = await db.execute('SELECT pg_backend_pid()');
  return result.single[0] as int;
}

class _DriverFixture {
  _DriverFixture({
    required this.driverId,
    required this.vehicleId,
    required this.shiftId,
  });

  final String driverId;
  final String vehicleId;
  final String shiftId;
  final String breakRequestId = const Uuid().v4();
  final List<String> rideIds = [];
  final List<String> reservationIds = [];
}

Future<_DriverFixture> _createDriverFixture(Connection db) async {
  final id = const Uuid().v4();
  final fixture = _DriverFixture(
    driverId: 'd05-driver-$id',
    vehicleId: 'd05-vehicle-$id',
    shiftId: 'd05-shift-$id',
  );
  final now = DateTime.now().toUtc();
  await db.runTx((transaction) async {
    await transaction.execute(
      Sql.named('''
        INSERT INTO drivers (
          id, username, password_hash, first_name, last_name, phone, created_at
        ) VALUES (
          @id, @username, 'test', 'D05', 'Synthetic', '000', @now
        )
      '''),
      parameters: {
        'id': fixture.driverId,
        'username': 'd05-${const Uuid().v4()}',
        'now': now,
      },
    );
    await transaction.execute(
      Sql.named('''
        INSERT INTO vehicles (id, plate_number, created_at)
        VALUES (@id, @plate, @now)
      '''),
      parameters: {
        'id': fixture.vehicleId,
        'plate': fixture.vehicleId,
        'now': now,
      },
    );
    await transaction.execute(
      Sql.named('''
        INSERT INTO driver_shifts (id, driver_id, vehicle_id, started_at)
        VALUES (@id, @driverId, @vehicleId, @now)
      '''),
      parameters: {
        'id': fixture.shiftId,
        'driverId': fixture.driverId,
        'vehicleId': fixture.vehicleId,
        'now': now,
      },
    );
    await transaction.execute(
      Sql.named('''
        INSERT INTO driver_queue_states (
          shift_id, availability, queue_priority_since,
          break_started_at, has_pending_offer
        ) VALUES (@shiftId, 'available', @now, NULL, FALSE)
      '''),
      parameters: {'shiftId': fixture.shiftId, 'now': now},
    );
  });
  return fixture;
}

Future<String> _insertAssignedRide(
  Connection db,
  _DriverFixture fixture, {
  required String status,
}) async {
  final rideId = 'd05-ride-${const Uuid().v4()}';
  final now = DateTime.now().toUtc();
  await db.execute(
    Sql.named('''
      INSERT INTO rides (
        id, pickup, destination, passengers, requested_at, status,
        assigned_driver_id, assigned_vehicle_id,
        manual_acceptance_shift_id, manual_acceptance_queue_priority_since
      ) VALUES (
        @id, 'D05 synthetic pickup', 'D05 synthetic destination', 1,
        @now, @status, @driverId, @vehicleId, @shiftId, @now
      )
    '''),
    parameters: {
      'id': rideId,
      'now': now,
      'status': status,
      'driverId': fixture.driverId,
      'vehicleId': fixture.vehicleId,
      'shiftId': fixture.shiftId,
    },
  );
  return rideId;
}

Future<String> _insertUnassignedRide(
  Connection db, {
  required String status,
}) async {
  final rideId = 'd05-ride-${const Uuid().v4()}';
  await db.execute(
    Sql.named('''
      INSERT INTO rides (
        id, pickup, destination, passengers, requested_at, status
      ) VALUES (
        @id, 'D05 synthetic pickup', 'D05 synthetic destination', 1,
        @now, @status
      )
    '''),
    parameters: {'id': rideId, 'now': DateTime.now().toUtc(), 'status': status},
  );
  return rideId;
}

Future<void> _setQueueAvailability(
  Connection db,
  _DriverFixture fixture,
  String availability,
) async {
  await db.execute(
    Sql.named('''
      UPDATE driver_queue_states SET availability = @availability
      WHERE shift_id = @shiftId
    '''),
    parameters: {'availability': availability, 'shiftId': fixture.shiftId},
  );
}

Future<Map<String, String?>> _snapshotOperationalState(
  Connection db,
  _DriverFixture fixture,
) async {
  final shift = await db.execute(
    Sql.named('''
      SELECT md5(to_jsonb(s)::text)
      FROM driver_shifts s WHERE id = @id
    '''),
    parameters: {'id': fixture.shiftId},
  );
  final queue = await db.execute(
    Sql.named('''
      SELECT md5(to_jsonb(q)::text)
      FROM driver_queue_states q WHERE shift_id = @id
    '''),
    parameters: {'id': fixture.shiftId},
  );
  final rides = <String, String?>{};
  for (final rideId in fixture.rideIds) {
    final row = await db.execute(
      Sql.named('SELECT md5(to_jsonb(r)::text) FROM rides r WHERE id = @id'),
      parameters: {'id': rideId},
    );
    rides[rideId] = row.single[0] as String?;
  }
  final reservations = <String, String?>{};
  for (final reservationId in fixture.reservationIds) {
    final row = await db.execute(
      Sql.named('''
        SELECT md5(to_jsonb(r)::text)
        FROM ride_reservations r WHERE id = @id
      '''),
      parameters: {'id': reservationId},
    );
    reservations[reservationId] = row.single[0] as String?;
  }
  return {
    'shift': shift.single[0] as String?,
    'queue': queue.single[0] as String?,
    ...rides.map((key, value) => MapEntry('ride:$key', value)),
    ...reservations.map((key, value) => MapEntry('reservation:$key', value)),
  };
}

Future<void> _deleteDriverFixture(Connection db, _DriverFixture fixture) async {
  await db.runTx((transaction) async {
    for (final reservationId in fixture.reservationIds) {
      await transaction.execute(
        Sql.named('DELETE FROM ride_reservations WHERE id = @id'),
        parameters: {'id': reservationId},
      );
    }
    for (final rideId in fixture.rideIds) {
      await transaction.execute(
        Sql.named('DELETE FROM rides WHERE id = @id'),
        parameters: {'id': rideId},
      );
    }
    await transaction.execute(
      Sql.named('DELETE FROM driver_queue_states WHERE shift_id = @shiftId'),
      parameters: {'shiftId': fixture.shiftId},
    );
    await transaction.execute(
      Sql.named('DELETE FROM driver_break_requests WHERE shift_id = @shiftId'),
      parameters: {'shiftId': fixture.shiftId},
    );
    await transaction.execute(
      Sql.named('DELETE FROM driver_shifts WHERE id = @shiftId'),
      parameters: {'shiftId': fixture.shiftId},
    );
    await transaction.execute(
      Sql.named('DELETE FROM vehicles WHERE id = @id'),
      parameters: {'id': fixture.vehicleId},
    );
    await transaction.execute(
      Sql.named('DELETE FROM drivers WHERE id = @id'),
      parameters: {'id': fixture.driverId},
    );
  });
}

Future<Connection> _openVerifiedConnection(_TestDatabaseConfig config) async {
  Connection? connection;
  try {
    connection = await Connection.open(
      Endpoint(
        host: config.host,
        port: config.port,
        database: config.database,
        username: config.username,
        password: config.password,
      ),
      settings: const ConnectionSettings(sslMode: SslMode.disable),
    );
    final identity = await connection.execute('''
      SELECT current_database(), current_user,
             host(inet_server_addr()), inet_server_port(),
             (SELECT system_identifier::text FROM pg_control_system())
    ''');
    final row = identity.single;
    expect(row[0], 'city6_test');
    expect(row[1], 'city6_test_runner');
    expect(row[2], '127.0.0.1');
    expect(row[3], 5433);
    expect(row[4].toString(), _expectedSystemIdentifier);
    return connection;
  } catch (_) {
    await connection?.close();
    fail(
      'Refusing PostgreSQL test writes: the connected server identity could '
      'not be proven as the approved isolated city6_test cluster.',
    );
  }
}

class _TestDatabaseConfig {
  const _TestDatabaseConfig({
    required this.host,
    required this.port,
    required this.database,
    required this.username,
    required this.password,
  });

  final String host;
  final int port;
  final String database;
  final String username;
  final String password;

  static _TestDatabaseConfig? fromEnvironment() {
    final environment = Platform.environment;
    final host = environment['CITY6_TEST_DB_HOST'];
    final port = int.tryParse(environment['CITY6_TEST_DB_PORT'] ?? '');
    final database = environment['CITY6_TEST_DB_NAME'];
    final username = environment['CITY6_TEST_DB_USER'];
    final password = environment['CITY6_TEST_DB_PASSWORD'];
    final systemIdentifier = environment['CITY6_TEST_DB_SYSTEM_IDENTIFIER'];
    if (host != '127.0.0.1' ||
        port != 5433 ||
        database != 'city6_test' ||
        username != 'city6_test_runner' ||
        password == null ||
        password.isEmpty ||
        systemIdentifier != _expectedSystemIdentifier) {
      return null;
    }
    return _TestDatabaseConfig(
      host: host!,
      port: port!,
      database: database!,
      username: username!,
      password: password,
    );
  }
}
