import 'dart:io';
import 'dart:math';

import 'package:gocity6_backend/auth/passenger_authentication_service.dart';
import 'package:gocity6_backend/auth/passenger_session_repository.dart';
import 'package:gocity6_backend/auth/passenger_session_service.dart';
import 'package:gocity6_backend/auth/passenger_sms_auth_repository.dart';
import 'package:gocity6_backend/auth/passenger_token_service.dart';
import 'package:gocity6_backend/auth/postgres_passenger_session_repository.dart';
import 'package:gocity6_backend/auth/postgres_passenger_sms_auth_repository.dart';
import 'package:gocity6_backend/ride/postgres_ride_request_repository.dart';
import 'package:gocity6_backend/ride/ride_request.dart';
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

void main() {
  final configuredPort = int.tryParse(
    Platform.environment['CITY6_TEST_DB_PORT'] ?? '',
  );
  final password = Platform.environment['CITY6_TEST_DB_PASSWORD'];
  final user =
      Platform.environment['CITY6_TEST_DB_USER'] ?? 'city6_test_runner';
  final fixtureTag = const Uuid().v4();
  final passengerIds = <String>[];
  final rideIds = <String>[];
  final challengeIds = <String>[];
  late Pool database;
  late DateTime clock;
  late PostgresPassengerSessionRepository repository;
  late PassengerSessionService sessions;
  late String rateSecret;

  Future<String> newPhone() async {
    final random = Random.secure();
    for (var attempt = 0; attempt < 40; attempt++) {
      final candidate =
          '+359888${List<int>.generate(6, (_) => random.nextInt(10)).join()}';
      final exists = await database.execute(
        Sql.named('''
          SELECT EXISTS (
            SELECT 1 FROM passengers WHERE phone_e164 = @phone
            UNION ALL
            SELECT 1 FROM passenger_sms_verification_challenges
            WHERE phone_e164 = @phone
              AND status IN ('sending', 'pending', 'checking', 'send_unknown')
            UNION ALL
            SELECT 1 FROM passenger_phone_restrictions
            WHERE phone_e164 = @phone AND lifted_at IS NULL
              AND (expires_at IS NULL OR expires_at > clock_timestamp())
          )
        '''),
        parameters: {'phone': candidate},
      );
      if (exists.single[0] == false) return candidate;
    }
    throw StateError('Could not allocate a unique isolated test phone.');
  }

  Future<String> insertPassenger({
    required String phone,
    required DateTime lastActivity,
  }) async {
    final id = const Uuid().v4();
    passengerIds.add(id);
    await database.execute(
      Sql.named('''
        INSERT INTO passengers (
          id, username, password_hash, status, phone_e164,
          phone_verified_at, last_meaningful_activity_at
        ) VALUES (@id, NULL, NULL, 'active', @phone, @verified, @activity)
      '''),
      parameters: {
        'id': id,
        'phone': phone,
        'verified': lastActivity,
        'activity': lastActivity,
      },
    );
    return id;
  }

  Future<String> addCheckingChallenge(String phone) async {
    final databaseClock = await database.execute('SELECT clock_timestamp()');
    clock = (databaseClock.single[0] as DateTime).toUtc();
    final id = const Uuid().v4();
    challengeIds.add(id);
    await database.execute(
      Sql.named('''
        INSERT INTO passenger_sms_verification_challenges (
          challenge_id, phone_e164, region_code, status, expires_at,
          created_at, last_sent_at
        ) VALUES (@id::uuid, @phone, 'BG', 'checking', @expires,
                  @created, @sent)
      '''),
      parameters: {
        'id': id,
        'phone': phone,
        'expires': clock.add(const Duration(minutes: 10)),
        'created': clock,
        'sent': clock,
      },
    );
    return id;
  }

  Future<void> verifyIdentity() async {
    final result = await database.execute(
      'SELECT current_database(), current_user, current_schema(), '
      'host(inet_server_addr()), inet_server_port()',
    );
    expect(result.single[0], 'city6_test');
    expect(result.single[1], user);
    expect(result.single[2], 'public');
    expect(['127.0.0.1', '::1'], contains(result.single[3]));
    expect(result.single[4], 5433);
  }

  setUpAll(() async {
    final dbPassword = password;
    if (configuredPort != 5433 || dbPassword == null || dbPassword.isEmpty) {
      return;
    }
    database = Pool.withEndpoints(
      [
        Endpoint(
          host: '127.0.0.1',
          port: 5433,
          database: 'city6_test',
          username: user,
          password: dbPassword,
        ),
      ],
      settings: const PoolSettings(
        sslMode: SslMode.disable,
        maxConnectionCount: 8,
      ),
    );
    await verifyIdentity();
    final schema = await database.execute('''
      SELECT to_regclass('public.passenger_sessions'),
             to_regclass('public.passenger_refresh_token_history'),
             to_regclass('public.passenger_activity_events'),
             to_regclass('public.passenger_lifecycle_events'),
             EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema='public' AND table_name='passengers'
                 AND column_name='last_meaningful_activity_at')
    ''');
    expect(schema.single[0], isNotNull, reason: 'Migration 028 is required.');
    expect(schema.single[1], isNotNull);
    expect(schema.single[2], isNotNull);
    expect(schema.single[3], isNotNull);
    expect(schema.single[4], isTrue);
  });

  setUp(() {
    clock = DateTime.utc(2026, 11, 17, 12);
    if (configuredPort != 5433 || password == null || password.isEmpty) return;
    repository = PostgresPassengerSessionRepository(
      database: database,
      clock: () => clock,
    );
    sessions = PassengerSessionService(
      repository: repository,
      tokenService: PassengerTokenService(secret: 'session-test-jwt-secret'),
      refreshSecret: 'isolated-passenger-refresh-test-secret-32',
      clock: () => clock,
    );
    rateSecret = 'isolated-sms-rate-test-secret-$fixtureTag';
  });

  tearDownAll(() async {
    if (configuredPort != 5433 || password == null || password.isEmpty) return;
    if (passengerIds.isNotEmpty) {
      await database.runTx((tx) async {
        final parameters = <String, Object?>{};
        final slots = <String>[];
        for (var i = 0; i < passengerIds.length; i++) {
          final key = 'p$i';
          parameters[key] = passengerIds[i];
          slots.add('@$key');
        }
        final passengerPredicate = 'passenger_id IN (${slots.join(',')})';
        await tx.execute(
          Sql.named(
            'DELETE FROM passenger_phone_verification_audit WHERE $passengerPredicate',
          ),
          parameters: parameters,
        );
        await tx.execute(
          Sql.named(
            'DELETE FROM passenger_activity_events WHERE $passengerPredicate',
          ),
          parameters: parameters,
        );
        await tx.execute(
          Sql.named(
            'DELETE FROM passenger_lifecycle_events WHERE $passengerPredicate',
          ),
          parameters: parameters,
        );
        await tx.execute(
          Sql.named('''
            DELETE FROM passenger_refresh_token_history
            WHERE session_id IN (SELECT session_id FROM passenger_sessions
              WHERE passenger_id IN (${slots.join(',')}))
          '''),
          parameters: parameters,
        );
        await tx.execute(
          Sql.named(
            'DELETE FROM passenger_sessions WHERE passenger_id IN (${slots.join(',')})',
          ),
          parameters: parameters,
        );
        if (rideIds.isNotEmpty) {
          final rideParameters = <String, Object?>{};
          final rideSlots = <String>[];
          for (var i = 0; i < rideIds.length; i++) {
            final key = 'r$i';
            rideParameters[key] = rideIds[i];
            rideSlots.add('@$key');
          }
          await tx.execute(
            Sql.named('DELETE FROM rides WHERE id IN (${rideSlots.join(',')})'),
            parameters: rideParameters,
          );
        }
        await tx.execute(
          Sql.named('DELETE FROM passengers WHERE id IN (${slots.join(',')})'),
          parameters: parameters,
        );
      });
    }
    if (challengeIds.isNotEmpty) {
      final parameters = <String, Object?>{};
      final slots = <String>[];
      for (var i = 0; i < challengeIds.length; i++) {
        final key = 'c$i';
        parameters[key] = challengeIds[i];
        slots.add('@$key::uuid');
      }
      await database.execute(
        Sql.named(
          'DELETE FROM passenger_phone_verification_audit WHERE challenge_id IN (${slots.join(',')})',
        ),
        parameters: parameters,
      );
      await database.execute(
        Sql.named(
          'DELETE FROM passenger_sms_verification_challenges WHERE challenge_id IN (${slots.join(',')})',
        ),
        parameters: parameters,
      );
    }
    if (passengerIds.isNotEmpty || challengeIds.isNotEmpty) {
      final parameters = <String, Object?>{};
      final passengerSlots = <String>[];
      for (var i = 0; i < passengerIds.length; i++) {
        final key = 'rp$i';
        parameters[key] = passengerIds[i];
        passengerSlots.add('@$key');
      }
      final challengeSlots = <String>[];
      for (var i = 0; i < challengeIds.length; i++) {
        final key = 'rc$i';
        parameters[key] = challengeIds[i];
        challengeSlots.add('@$key::uuid');
      }
      final passengerIn = passengerSlots.isEmpty
          ? 'NULL'
          : passengerSlots.join(',');
      final challengeIn = challengeSlots.isEmpty
          ? 'NULL'
          : challengeSlots.join(',');
      final residue = await database.execute(
        Sql.named('''
          SELECT
            (SELECT count(*) FROM passengers WHERE id IN ($passengerIn)) +
            (SELECT count(*) FROM rides WHERE id IN (${rideIds.isEmpty ? 'NULL' : _slots(rideIds, 'rr', parameters)})) +
            (SELECT count(*) FROM passenger_sessions WHERE passenger_id IN ($passengerIn)) +
            (SELECT count(*) FROM passenger_activity_events WHERE passenger_id IN ($passengerIn)) +
            (SELECT count(*) FROM passenger_lifecycle_events WHERE passenger_id IN ($passengerIn)) +
            (SELECT count(*) FROM passenger_sms_verification_challenges WHERE challenge_id IN ($challengeIn))
        '''),
        parameters: parameters,
      );
      expect(
        residue.single[0],
        0,
        reason: 'Fixture cleanup verification failed.',
      );
    }
    await database.close();
  });

  test(
    'refresh rotation persists and same request ID recovers a lost response',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      await verifyIdentity();
      final passengerId = await insertPassenger(
        phone: await newPhone(),
        lastActivity: clock.subtract(const Duration(days: 1)),
      );
      final created = await sessions.createSession(
        passenger: AuthenticatedPassenger(
          id: passengerId,
          username: null,
          authMethod: 'phone',
        ),
      );
      final requestId = const Uuid().v4();
      final first = await sessions.refresh(
        refreshToken: created.refreshToken,
        refreshRequestId: requestId,
      );
      final retry = await sessions.refresh(
        refreshToken: created.refreshToken,
        refreshRequestId: requestId,
      );

      expect(first?.refreshToken, isNotNull);
      expect(retry?.refreshToken, first?.refreshToken);
      expect(retry?.passengerId, passengerId);
      final history = await database.execute(
        Sql.named('''
          SELECT count(*), count(*) FILTER (WHERE consumed_at IS NOT NULL),
                 bool_and(length(token_digest) = 64)
          FROM passenger_refresh_token_history h
          JOIN passenger_sessions s USING (session_id)
          WHERE s.passenger_id = @id
        '''),
        parameters: {'id': passengerId},
      );
      expect(history.single[0], 2);
      expect(history.single[1], 1);
      expect(history.single[2], isTrue);
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );

  test(
    'parallel duplicate refresh requests produce one generation',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      final passengerId = await insertPassenger(
        phone: await newPhone(),
        lastActivity: clock.subtract(const Duration(days: 1)),
      );
      final created = await sessions.createSession(
        passenger: AuthenticatedPassenger(
          id: passengerId,
          username: null,
          authMethod: 'phone',
        ),
      );
      final requestId = const Uuid().v4();
      final results = await Future.wait([
        sessions.refresh(
          refreshToken: created.refreshToken,
          refreshRequestId: requestId,
        ),
        sessions.refresh(
          refreshToken: created.refreshToken,
          refreshRequestId: requestId,
        ),
      ]);
      expect(results[0]?.refreshToken, isNotNull);
      expect(results[1]?.refreshToken, results[0]?.refreshToken);
      final generations = await database.execute(
        Sql.named('''
          SELECT current_generation FROM passenger_sessions
          WHERE passenger_id = @id
        '''),
        parameters: {'id': passengerId},
      );
      expect(generations.single[0], 1);
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );

  test(
    'PostgreSQL calendar-month cutoff handles month-end exactly',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      final passengerId = await insertPassenger(
        phone: await newPhone(),
        lastActivity: DateTime.utc(2026, 8, 31, 12),
      );
      final oneMicrosecondEarly = DateTime.utc(
        2027,
        2,
        28,
        12,
      ).subtract(const Duration(microseconds: 1));
      expect(
        await repository.enforceInactivity(
          passengerId: passengerId,
          now: oneMicrosecondEarly,
        ),
        isTrue,
      );
      expect(
        await repository.enforceInactivity(
          passengerId: passengerId,
          now: DateTime.utc(2027, 2, 28, 12),
        ),
        isFalse,
      );
      final status = await database.execute(
        Sql.named('SELECT status FROM passengers WHERE id = @id'),
        parameters: {'id': passengerId},
      );
      expect(status.single[0], 'disabled');
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );

  test(
    'calendar-month inactivity deactivates account, revokes sessions, and releases phone without deleting ride history',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      final phone = await newPhone();
      final exactlyDue = DateTime.utc(2026, 5, 17, 12);
      final passengerId = await insertPassenger(
        phone: phone,
        lastActivity: clock.subtract(const Duration(days: 1)),
      );
      final rideId = const Uuid().v4();
      rideIds.add(rideId);
      await PostgresRideRequestRepository(database: database).save(
        RideRequest(
          id: rideId,
          passengerId: passengerId,
          pickup: 'session lifecycle fixture',
          destination: 'retained ride history',
          passengers: 1,
          requestedAt: exactlyDue,
        ),
      );
      final created = await sessions.createSession(
        passenger: AuthenticatedPassenger(
          id: passengerId,
          username: null,
          authMethod: 'phone',
        ),
      );
      await database.execute(
        Sql.named('''
          UPDATE passengers SET last_meaningful_activity_at = @activity
          WHERE id = @id
        '''),
        parameters: {'id': passengerId, 'activity': exactlyDue},
      );
      clock = DateTime.utc(2026, 11, 17, 12);

      expect(
        await repository.enforceInactivity(
          passengerId: passengerId,
          now: clock,
        ),
        isFalse,
      );
      final profile = await database.execute(
        Sql.named('''
          SELECT status, deactivation_reason, phone_e164, phone_verified_at
          FROM passengers WHERE id = @id
        '''),
        parameters: {'id': passengerId},
      );
      expect(profile.single[0], 'disabled');
      expect(profile.single[1], 'inactivity');
      expect(profile.single[2], isNull);
      expect(profile.single[3], isNull);
      expect(
        await repository.isSessionActive(
          passengerId: passengerId,
          sessionId: created.sessionId,
        ),
        isFalse,
      );
      final retainedRide = await database.execute(
        Sql.named('SELECT passenger_id FROM rides WHERE id = @id'),
        parameters: {'id': rideId},
      );
      expect(retainedRide.single[0], passengerId);
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );

  test(
    'periodic expiry cleanup is idempotent after restart-style rerun',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      final databaseClock = await database.execute('SELECT clock_timestamp()');
      clock = (databaseClock.single[0] as DateTime).toUtc();
      final dueAt = databaseCalendarMonthsAfter(clock, -6);
      final passengerId = await insertPassenger(
        phone: await newPhone(),
        lastActivity: dueAt.subtract(const Duration(days: 1)),
      );

      expect(
        await repository.deactivateDuePassengers(
          // The PostgreSQL worker intentionally uses its own authoritative
          // clock; this argument remains for repository interface parity.
          now: DateTime.utc(2000),
          batchSize: 10,
        ),
        1,
      );
      expect(
        await repository.deactivateDuePassengers(
          now: DateTime.utc(2000),
          batchSize: 10,
        ),
        0,
      );
      final row = await database.execute(
        Sql.named('''
          SELECT status, deactivation_reason, phone_e164
          FROM passengers WHERE id = @id
        '''),
        parameters: {'id': passengerId},
      );
      expect(row.single[0], 'disabled');
      expect(row.single[1], 'inactivity');
      expect(row.single[2], isNull);
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );

  test(
    'periodic cleanup and concurrent foreground activity deactivate only once at expiry',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      final databaseClock = await database.execute('SELECT clock_timestamp()');
      clock = (databaseClock.single[0] as DateTime).toUtc();
      final dueAt = databaseCalendarMonthsAfter(clock, -6);
      final phone = await newPhone();
      final passengerId = await insertPassenger(
        phone: phone,
        lastActivity: dueAt.subtract(const Duration(days: 1)),
      );
      final eventId = const Uuid().v4();

      final results = await Future.wait<Object>([
        repository.deactivateDuePassengers(now: clock, batchSize: 10),
        repository.recordActivity(
          passengerId: passengerId,
          sessionId: null,
          eventId: eventId,
          activityType: 'interaction',
          now: clock,
        ),
      ]);

      expect(results[1], PassengerActivityResult.inactive);
      final profile = await database.execute(
        Sql.named('''
          SELECT status, deactivation_reason, phone_e164
          FROM passengers WHERE id = @id
        '''),
        parameters: {'id': passengerId},
      );
      expect(profile.single[0], 'disabled');
      expect(profile.single[1], 'inactivity');
      expect(profile.single[2], isNull);
      final lifecycleEvents = await database.execute(
        Sql.named('''
          SELECT count(*) FROM passenger_lifecycle_events
          WHERE passenger_id = @id AND event_type = 'deactivated_inactivity'
        '''),
        parameters: {'id': passengerId},
      );
      expect(lifecycleEvents.single[0], 1);
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );

  test(
    'due verified phone can be released and re-registered without deleting prior Passenger ID',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      final phone = await newPhone();
      final passengerId = await insertPassenger(
        phone: phone,
        lastActivity: DateTime.utc(2026, 5, 17, 12),
      );
      final oldRideId = const Uuid().v4();
      rideIds.add(oldRideId);
      await PostgresRideRequestRepository(database: database).save(
        RideRequest(
          id: oldRideId,
          passengerId: passengerId,
          pickup: 'retained passenger history',
          destination: 'destination',
          passengers: 1,
          requestedAt: DateTime.utc(2026, 5, 17, 12),
        ),
      );
      final challengeId = await addCheckingChallenge(phone);
      final smsRepository = PostgresPassengerSmsAuthRepository(
        database: database,
        rateLimitSecret: rateSecret,
        clock: () => clock,
      );
      final completed = await smsRepository.approveVerification(
        challengeId: challengeId,
        phoneHash: List.filled(64, 'a').join(),
        ipHash: List.filled(64, 'b').join(),
      );

      expect(completed.result, SmsVerificationCompletion.authenticated);
      expect(completed.passengerId, isNot(passengerId));
      passengerIds.add(completed.passengerId!);
      final profiles = await database.execute(
        Sql.named('''
          SELECT id, status, phone_e164, deactivation_reason
          FROM passengers WHERE id IN (@old, @new)
          ORDER BY id
        '''),
        parameters: {'old': passengerId, 'new': completed.passengerId},
      );
      expect(profiles, hasLength(2));
      final oldProfile = profiles
          .map((row) => row.toColumnMap())
          .singleWhere((row) => row['id'] == passengerId);
      final newProfile = profiles
          .map((row) => row.toColumnMap())
          .singleWhere((row) => row['id'] == completed.passengerId);
      expect(oldProfile['status'], 'disabled');
      expect(oldProfile['deactivation_reason'], 'inactivity');
      expect(oldProfile['phone_e164'], isNull);
      expect(newProfile['status'], 'active');
      expect(newProfile['phone_e164'], phone);
      final ride = await database.execute(
        Sql.named('SELECT passenger_id FROM rides WHERE id = @id'),
        parameters: {'id': oldRideId},
      );
      expect(ride.single[0], passengerId);
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );

  test(
    'recent active verified phone preserves the existing Passenger ID',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      final phone = await newPhone();
      final passengerId = await insertPassenger(
        phone: phone,
        lastActivity: clock.subtract(const Duration(days: 1)),
      );
      final challengeId = await addCheckingChallenge(phone);
      final smsRepository = PostgresPassengerSmsAuthRepository(
        database: database,
        rateLimitSecret: rateSecret,
        clock: () => clock,
      );
      final completed = await smsRepository.approveVerification(
        challengeId: challengeId,
        phoneHash: List.filled(64, 'c').join(),
        ipHash: List.filled(64, 'd').join(),
      );
      expect(completed.result, SmsVerificationCompletion.authenticated);
      expect(completed.passengerId, passengerId);
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );

  test(
    'refresh, activity, replay, and logout obey session persistence rules',
    () async {
      if (configuredPort != 5433 || password == null || password.isEmpty) {
        markTestSkipped('Isolated city6_test:5433 credentials are required.');
      }
      final passengerId = await insertPassenger(
        phone: await newPhone(),
        lastActivity: clock.subtract(const Duration(days: 1)),
      );
      final issued = await sessions.createSession(
        passenger: AuthenticatedPassenger(
          id: passengerId,
          username: null,
          authMethod: 'phone',
        ),
      );
      final activityId = const Uuid().v4();
      expect(
        await sessions.recordActivity(
          passengerId: passengerId,
          sessionId: issued.sessionId,
          eventId: activityId,
          activityType: 'interaction',
        ),
        PassengerActivityResult.recorded,
      );
      expect(
        await sessions.recordActivity(
          passengerId: passengerId,
          sessionId: issued.sessionId,
          eventId: activityId,
          activityType: 'interaction',
        ),
        PassengerActivityResult.duplicate,
      );
      final refreshed = await sessions.refresh(
        refreshToken: issued.refreshToken,
        refreshRequestId: const Uuid().v4(),
      );
      expect(refreshed, isNotNull);
      await sessions.logout(refreshToken: refreshed!.refreshToken);
      expect(
        await repository.isSessionActive(
          passengerId: passengerId,
          sessionId: issued.sessionId,
        ),
        isFalse,
      );
    },
    skip: configuredPort != 5433 || password == null || password.isEmpty
        ? 'Isolated city6_test:5433 credentials are required.'
        : false,
  );
}

String _slots(
  List<String> values,
  String prefix,
  Map<String, Object?> parameters,
) {
  final slots = <String>[];
  for (var i = 0; i < values.length; i++) {
    final key = '$prefix$i';
    parameters[key] = values[i];
    slots.add('@$key');
  }
  return slots.join(',');
}
