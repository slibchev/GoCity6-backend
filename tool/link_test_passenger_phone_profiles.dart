import 'dart:io';

import 'package:gocity6_backend/auth/passenger_phone_number_parser.dart';
import 'package:postgres/postgres.dart';

/// Links the two established test profiles to explicitly supplied, isolated
/// test phone identities. This tool refuses every database except city6_test
/// served on loopback port 5433.
Future<void> main() async {
  final port = int.tryParse(Platform.environment['CITY6_TEST_DB_PORT'] ?? '');
  final password = Platform.environment['CITY6_TEST_DB_PASSWORD'];
  final user =
      Platform.environment['CITY6_TEST_DB_USER'] ?? 'city6_test_runner';
  final firstRaw = Platform.environment['CITY6_TEST_PASSENGER_1_PHONE'];
  final secondRaw = Platform.environment['CITY6_TEST_PASSENGER_2_PHONE'];
  if (port != 5433 ||
      password == null ||
      password.isEmpty ||
      firstRaw == null ||
      secondRaw == null) {
    stderr.writeln(
      'Set test-only DB credentials, CITY6_TEST_DB_PORT=5433, and both '
      'CITY6_TEST_PASSENGER_*_PHONE values.',
    );
    exitCode = 2;
    return;
  }

  late final String firstPhone;
  late final String secondPhone;
  try {
    final parser = PassengerPhoneNumberParser();
    firstPhone = parser.parse(firstRaw).e164;
    secondPhone = parser.parse(secondRaw).e164;
  } on PassengerPhoneNumberException {
    stderr.writeln('Both test phone values must be supported mobile numbers.');
    exitCode = 2;
    return;
  }
  if (firstPhone == secondPhone) {
    stderr.writeln('Passenger 1 and Passenger 2 need separate test numbers.');
    exitCode = 2;
    return;
  }

  final database = await Connection.open(
    Endpoint(
      host: '127.0.0.1',
      port: 5433,
      database: 'city6_test',
      username: user,
      password: password,
    ),
    settings: const ConnectionSettings(sslMode: SslMode.disable),
  );
  try {
    final identity = await database.execute(
      'SELECT current_database(), current_user, current_schema(), '
      'host(inet_server_addr()), inet_server_port()',
    );
    final row = identity.single;
    if (row[0] != 'city6_test' ||
        row[1] != user ||
        row[2] != 'public' ||
        !['127.0.0.1', '::1'].contains(row[3]) ||
        row[4] != 5433) {
      throw StateError(
        'Database identity did not match the isolated test target.',
      );
    }

    await database.runTx((tx) async {
      for (final phone in [firstPhone, secondPhone]..sort()) {
        await tx.execute(
          Sql.named(
            'SELECT pg_advisory_xact_lock(hashtextextended(@phone, 0))',
          ),
          parameters: {'phone': phone},
        );
      }

      final profiles = <({String id, String phone, String? currentPhone})>[];
      for (final entry in [
        ('city6_passenger_01', firstPhone),
        ('city6_passenger_02', secondPhone),
      ]) {
        final passenger = await tx.execute(
          Sql.named('''
            SELECT id, username, password_hash, status,
                   phone_e164, phone_verified_at
            FROM passengers
            WHERE username = @username
            FOR UPDATE
          '''),
          parameters: {'username': entry.$1},
        );
        if (passenger.isEmpty) {
          throw StateError('An expected test Passenger profile was not found.');
        }
        final profile = passenger.single.toColumnMap();
        if (profile['password_hash'] == null || profile['status'] != 'active') {
          throw StateError(
            'A test Passenger profile is not an active legacy profile.',
          );
        }
        final currentPhone = profile['phone_e164'] as String?;
        final verifiedAt = profile['phone_verified_at'];
        if (currentPhone != null &&
            (currentPhone != entry.$2 || verifiedAt == null)) {
          throw StateError(
            'A test Passenger already has a different phone identity.',
          );
        }
        final duplicate = await tx.execute(
          Sql.named('''
            SELECT id FROM passengers
            WHERE phone_e164 = @phone AND id <> @passengerId
            FOR UPDATE
          '''),
          parameters: {'phone': entry.$2, 'passengerId': profile['id']},
        );
        if (duplicate.isNotEmpty) {
          throw StateError(
            'A test phone is already attached to another Passenger.',
          );
        }
        final activeChallenge = await tx.execute(
          Sql.named('''
            SELECT EXISTS (
              SELECT 1 FROM passenger_sms_verification_challenges
              WHERE phone_e164 = @phone
                AND status IN ('sending', 'pending', 'checking', 'send_unknown')
            )
          '''),
          parameters: {'phone': entry.$2},
        );
        if (activeChallenge.single[0] == true) {
          throw StateError(
            'A test phone has an active SMS verification challenge.',
          );
        }
        final restricted = await tx.execute(
          Sql.named('''
            SELECT EXISTS (
              SELECT 1 FROM passenger_phone_restrictions
              WHERE phone_e164 = @phone
                AND lifted_at IS NULL
                AND (expires_at IS NULL OR expires_at > clock_timestamp())
            )
          '''),
          parameters: {'phone': entry.$2},
        );
        if (restricted.single[0] == true) {
          throw StateError(
            'A test phone has an active administrative restriction.',
          );
        }
        profiles.add((
          id: profile['id'] as String,
          phone: entry.$2,
          currentPhone: currentPhone,
        ));
      }

      for (final profile in profiles.where(
        (item) => item.currentPhone == null,
      )) {
        await tx.execute(
          Sql.named('''
            UPDATE passengers
            SET phone_e164 = @phone,
                phone_verified_at = clock_timestamp(),
                updated_at = clock_timestamp()
            WHERE id = @id AND phone_e164 IS NULL
          '''),
          parameters: {'id': profile.id, 'phone': profile.phone},
        );
        await tx.execute(
          Sql.named('''
            INSERT INTO passenger_phone_identity_audit (
              passenger_id, phone_e164, action, admin_actor, reason
            ) VALUES (
              @id, @phone, 'assigned',
              'city6_test_sms_fixture',
              'Isolated city6_test mock-SMS identity fixture'
            )
          '''),
          parameters: {'id': profile.id, 'phone': profile.phone},
        );
      }
    });
    stdout.writeln('Passenger 1 and Passenger 2 test identities are ready.');
  } catch (_) {
    stderr.writeln('Test identity setup failed; transaction was rolled back.');
    exitCode = 1;
  } finally {
    await database.close();
  }
}
