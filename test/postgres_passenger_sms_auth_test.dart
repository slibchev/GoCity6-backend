import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'dart:convert';

import 'package:gocity6_backend/auth/passenger_phone_sms_auth_service.dart';
import 'package:gocity6_backend/auth/passenger_sms_verification_provider.dart';
import 'package:gocity6_backend/auth/postgres_passenger_auth_repository.dart';
import 'package:gocity6_backend/auth/postgres_passenger_sms_auth_repository.dart';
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
  if (configuredPort != 5433 || password == null || password.isEmpty) {
    test(
      'Passenger SMS PostgreSQL integration requires isolated city6_test:5433',
      () {},
      skip: 'Set CITY6_TEST_DB_PORT=5433 and test-only credentials.',
    );
    return;
  }

  final testRateSecret = '${const Uuid().v4()}${const Uuid().v4()}';
  final testMockSecret = '${const Uuid().v4()}${const Uuid().v4()}';
  final phones = <String>[];
  final challengeIds = <String>[];
  final concurrentConnections = <Connection>[];
  late Connection database;

  Future<Connection> openDatabase() => Connection.open(
    Endpoint(
      host: '127.0.0.1',
      port: 5433,
      database: 'city6_test',
      username: user,
      password: password,
    ),
    settings: const ConnectionSettings(sslMode: SslMode.disable),
  );

  String hash(String value) => Hmac(
    sha256,
    utf8.encode(testRateSecret),
  ).convert(utf8.encode(value)).toString();

  Future<String> uniqueTestPhone() async {
    final random = Random.secure();
    for (var attempt = 0; attempt < 20; attempt++) {
      final candidate =
          '+359888${List<int>.generate(6, (_) => random.nextInt(10)).join()}';
      final result = await database.execute(
        Sql.named('''
          SELECT EXISTS (
            SELECT 1 FROM passengers WHERE phone_e164 = @phone
            UNION ALL
            SELECT 1 FROM passenger_sms_verification_challenges
            WHERE phone_e164 = @phone
              AND status IN ('sending', 'pending', 'checking', 'send_unknown')
            UNION ALL
            SELECT 1 FROM passenger_phone_restrictions
            WHERE phone_e164 = @phone
              AND lifted_at IS NULL
              AND (expires_at IS NULL OR expires_at > clock_timestamp())
          )
        '''),
        parameters: {'phone': candidate},
      );
      if (result.single[0] == false) return candidate;
    }
    throw StateError('Could not allocate a unique isolated test phone.');
  }

  setUpAll(() async {
    database = await openDatabase();
    final identity = await database.execute(
      'SELECT current_database(), current_user, current_schema(), '
      'host(inet_server_addr()), inet_server_port()',
    );
    expect(identity.single[0], 'city6_test');
    expect(identity.single[1], user);
    expect(identity.single[2], 'public');
    expect(['127.0.0.1', '::1'], contains(identity.single[3]));
    expect(identity.single[4], 5433);

    final schema = await database.execute('''
      SELECT
        to_regclass('public.passenger_sms_verification_challenges'),
        to_regclass('public.passenger_sms_rate_limit_buckets'),
        to_regclass('public.passenger_phone_verification_audit'),
        EXISTS (SELECT 1 FROM information_schema.columns
          WHERE table_schema='public' AND table_name='passengers'
            AND column_name='username' AND is_nullable='YES'),
        EXISTS (SELECT 1 FROM information_schema.columns
          WHERE table_schema='public' AND table_name='passengers'
            AND column_name='password_hash' AND is_nullable='YES')
    ''');
    expect(schema.single[0], isNotNull, reason: 'Migration 027 is required.');
    expect(schema.single[1], isNotNull);
    expect(schema.single[2], isNotNull);
    expect(schema.single[3], isTrue);
    expect(schema.single[4], isTrue);
  });

  tearDownAll(() async {
    if (phones.isNotEmpty || challengeIds.isNotEmpty) {
      final params = <String, Object?>{};
      final phoneParams = <String, Object?>{};
      final challengeAndPhoneParams = <String, Object?>{};
      final phoneSlots = <String>[];
      final phoneHashSlots = <String>[];
      final challengeSlots = <String>[];
      for (var i = 0; i < phones.length; i++) {
        final key = 'phone$i';
        params[key] = phones[i];
        phoneParams[key] = phones[i];
        challengeAndPhoneParams[key] = phones[i];
        phoneSlots.add('@$key');
        final hashKey = 'phone_hash_$i';
        params[hashKey] = hash('phone:${phones[i]}');
        phoneHashSlots.add('@$hashKey');
      }
      for (var i = 0; i < challengeIds.length; i++) {
        final key = 'challenge_$i';
        params[key] = challengeIds[i];
        challengeAndPhoneParams[key] = challengeIds[i];
        challengeSlots.add('@$key::uuid');
      }
      final phonePredicate = phones.isEmpty
          ? 'FALSE'
          : 'phone_e164 IN (${phoneSlots.join(',')})';
      final challengePredicate = challengeIds.isEmpty
          ? 'FALSE'
          : 'challenge_id IN (${challengeSlots.join(',')})';
      final phoneHashPredicate = phones.isEmpty
          ? 'FALSE'
          : 'phone_hash IN (${phoneHashSlots.join(',')})';
      await database.runTx((tx) async {
        await tx.execute(
          Sql.named('''
            DELETE FROM passenger_phone_verification_audit
            WHERE $challengePredicate
              OR $phoneHashPredicate
              OR passenger_id IN (SELECT id FROM passengers WHERE $phonePredicate)
          '''),
          parameters: params,
        );
        await tx.execute(
          Sql.named('DELETE FROM passengers WHERE $phonePredicate'),
          parameters: phoneParams,
        );
        await tx.execute(
          Sql.named(
            'DELETE FROM passenger_sms_verification_challenges '
            'WHERE $challengePredicate OR $phonePredicate',
          ),
          parameters: challengeAndPhoneParams,
        );
      });
    }
    final subjects = <String>{
      for (final phone in phones) hash('phone:$phone'),
      hash('ip:127.0.0.1'),
      hash('global:sms'),
    };
    if (subjects.isNotEmpty) {
      final slots = <String>[];
      final params = <String, Object?>{};
      var index = 0;
      for (final subject in subjects) {
        final key = 'subject$index';
        slots.add('@$key');
        params[key] = subject;
        index++;
      }
      await database.execute(
        Sql.named(
          'DELETE FROM passenger_sms_rate_limit_buckets '
          'WHERE subject_hash IN (${slots.join(',')})',
        ),
        parameters: params,
      );
    }
    for (final connection in concurrentConnections) {
      await connection.close();
    }
    await database.close();
  });

  test(
    'Mock OTP persists a new phone profile and repeat login reuses its ID',
    () async {
      final firstPhone = await uniqueTestPhone();
      phones.add(firstPhone);
      final mock = MockVerifyProvider(mockSecret: testMockSecret);
      final repository = PostgresPassengerSmsAuthRepository(
        database: database,
        rateLimitSecret: testRateSecret,
      );
      final service = PassengerPhoneSmsAuthService(
        repository: repository,
        provider: mock,
        rateLimitSecret: testRateSecret,
      );

      final challenge = await service.requestCode(
        phoneNumber: firstPhone,
        ipAddress: '127.0.0.1',
      );
      challengeIds.add(challenge.challengeId);
      // Simulate a Backend crash after the external send but before finishSend
      // persisted pending. The next process must still be able to check it.
      await database.execute(
        Sql.named('''
          UPDATE passenger_sms_verification_challenges
          SET status = 'sending'
          WHERE challenge_id = @id::uuid
        '''),
        parameters: {'id': challenge.challengeId},
      );
      final restartedService = PassengerPhoneSmsAuthService(
        repository: repository,
        provider: MockVerifyProvider(mockSecret: testMockSecret),
        rateLimitSecret: testRateSecret,
      );
      final first = await restartedService.verifyCode(
        challengeId: challenge.challengeId,
        code: mock.codeForTesting(firstPhone, challenge.challengeId),
        ipAddress: '127.0.0.1',
      );
      expect(first.username, isNull);

      final persisted = await PostgresPassengerAuthRepository(
        database: database,
      ).findById(first.passengerId);
      expect(persisted?.status, 'active');
      expect(persisted?.username, isNull);
      expect(persisted?.passwordHash, isNull);
      expect(persisted?.phoneE164, firstPhone);
      expect(persisted?.phoneVerifiedAt, isNotNull);

      final secondChallenge = await service.requestCode(
        phoneNumber: firstPhone,
        ipAddress: '127.0.0.1',
      );
      challengeIds.add(secondChallenge.challengeId);
      final returning = await service.verifyCode(
        challengeId: secondChallenge.challengeId,
        code: mock.codeForTesting(firstPhone, secondChallenge.challengeId),
        ipAddress: '127.0.0.1',
      );
      expect(returning.passengerId, first.passengerId);
    },
  );

  test(
    'two separate verified phones receive different Passenger IDs',
    () async {
      final firstPhone = await uniqueTestPhone();
      var secondPhone = await uniqueTestPhone();
      while (secondPhone == firstPhone) {
        secondPhone = await uniqueTestPhone();
      }
      phones.addAll([firstPhone, secondPhone]);
      final mock = MockVerifyProvider(mockSecret: testMockSecret);
      final service = PassengerPhoneSmsAuthService(
        repository: PostgresPassengerSmsAuthRepository(
          database: database,
          rateLimitSecret: testRateSecret,
        ),
        provider: mock,
        rateLimitSecret: testRateSecret,
      );
      final firstChallenge = await service.requestCode(
        phoneNumber: firstPhone,
        ipAddress: '127.0.0.1',
      );
      final secondChallenge = await service.requestCode(
        phoneNumber: secondPhone,
        ipAddress: '127.0.0.1',
      );
      challengeIds.addAll([
        firstChallenge.challengeId,
        secondChallenge.challengeId,
      ]);
      final first = await service.verifyCode(
        challengeId: firstChallenge.challengeId,
        code: mock.codeForTesting(firstPhone, firstChallenge.challengeId),
        ipAddress: '127.0.0.1',
      );
      final second = await service.verifyCode(
        challengeId: secondChallenge.challengeId,
        code: mock.codeForTesting(secondPhone, secondChallenge.challengeId),
        ipAddress: '127.0.0.1',
      );
      expect(first.passengerId, isNot(second.passengerId));
    },
  );

  test(
    'concurrent starts, resend, and verification serialize for one phone',
    () async {
      final phone = await uniqueTestPhone();
      phones.add(phone);
      final mock = MockVerifyProvider(mockSecret: testMockSecret);
      final startConnectionOne = await openDatabase();
      final startConnectionTwo = await openDatabase();
      final resendConnection = await openDatabase();
      final lookupConnection = await openDatabase();
      concurrentConnections.addAll([
        startConnectionOne,
        startConnectionTwo,
        resendConnection,
        lookupConnection,
      ]);
      PassengerPhoneSmsAuthService serviceFor(Connection connection) =>
          PassengerPhoneSmsAuthService(
            repository: PostgresPassengerSmsAuthRepository(
              database: connection,
              rateLimitSecret: testRateSecret,
            ),
            provider: mock,
            rateLimitSecret: testRateSecret,
          );
      final serviceOne = serviceFor(startConnectionOne);
      final serviceTwo = serviceFor(startConnectionTwo);
      final resendService = serviceFor(resendConnection);
      final lookupService = serviceFor(lookupConnection);

      final starts = await Future.wait([
        serviceOne.requestCode(phoneNumber: phone, ipAddress: '127.0.0.1'),
        serviceTwo.requestCode(phoneNumber: phone, ipAddress: '127.0.0.1'),
      ]).timeout(const Duration(seconds: 10));
      expect(starts[0].challengeId, starts[1].challengeId);
      expect(mock.startCount, 1);
      final challengeId = starts.first.challengeId;
      challengeIds.add(challengeId);

      await database.execute(
        Sql.named('''
          UPDATE passenger_sms_verification_challenges
          SET last_sent_at = clock_timestamp() - INTERVAL '2 minutes'
          WHERE challenge_id = @id::uuid AND status = 'pending'
        '''),
        parameters: {'id': challengeId},
      );
      // Keep this concurrency scenario independent of its earlier start calls;
      // the dedicated rate-limit test verifies the three-start threshold.
      await database.execute(
        Sql.named('''
          DELETE FROM passenger_sms_rate_limit_buckets
          WHERE subject_hash = @subject
            AND limit_scope IN ('phone_hour', 'phone_day')
        '''),
        parameters: {'subject': hash('phone:$phone')},
      );
      await Future.wait([
        resendService.resendCode(
          challengeId: challengeId,
          ipAddress: '127.0.0.1',
        ),
        lookupService.requestCode(phoneNumber: phone, ipAddress: '127.0.0.1'),
      ]).timeout(const Duration(seconds: 10));
      expect(mock.startCount, 2);

      final correctCode = mock.codeForTesting(phone, challengeId);
      final results = await Future.wait<Object?>([
        serviceOne
            .verifyCode(
              challengeId: challengeId,
              code: correctCode,
              ipAddress: '127.0.0.1',
            )
            .then<Object?>((value) => value, onError: (Object error) => error),
        serviceTwo
            .verifyCode(
              challengeId: challengeId,
              code: correctCode,
              ipAddress: '127.0.0.1',
            )
            .then<Object?>((value) => value, onError: (Object error) => error),
      ]).timeout(const Duration(seconds: 10));
      expect(
        results.whereType<PassengerSmsAuthenticatedIdentity>(),
        hasLength(1),
      );
      expect(results.whereType<PassengerPhoneSmsException>(), hasLength(1));
    },
  );

  test(
    'persistent start rate limit blocks the fourth hourly request',
    () async {
      final phone = await uniqueTestPhone();
      phones.add(phone);
      final mock = MockVerifyProvider(mockSecret: testMockSecret);
      final service = PassengerPhoneSmsAuthService(
        repository: PostgresPassengerSmsAuthRepository(
          database: database,
          rateLimitSecret: testRateSecret,
        ),
        provider: mock,
        rateLimitSecret: testRateSecret,
      );
      final first = await service.requestCode(
        phoneNumber: phone,
        ipAddress: '127.0.0.1',
      );
      challengeIds.add(first.challengeId);
      await service.requestCode(phoneNumber: phone, ipAddress: '127.0.0.1');
      await service.requestCode(phoneNumber: phone, ipAddress: '127.0.0.1');
      await expectLater(
        service.requestCode(phoneNumber: phone, ipAddress: '127.0.0.1'),
        throwsA(isA<Exception>()),
      );
      expect(mock.startCount, 1);
    },
  );
}
