import 'dart:io';

import 'package:gocity6_backend/auth/passenger_sms_verification_provider.dart';
import 'package:postgres/postgres.dart';

/// Prints a test-only mock code for a persisted challenge. It is local CLI
/// tooling, never an HTTP endpoint, and refuses any non-test target.
Future<void> main(List<String> args) async {
  if (Platform.environment['CITY6_DB_NAME'] != 'city6_test' ||
      Platform.environment['CITY6_DB_PORT'] != '5433' ||
      Platform.environment['CITY6_TEST_DB_PORT'] != '5433' ||
      Platform.environment['CITY6_SMS_PROVIDER'] != 'mock') {
    stderr.writeln('Mock SMS codes are available only for city6_test:5433.');
    exitCode = 2;
    return;
  }
  final secret = Platform.environment['CITY6_TEST_SMS_MOCK_SECRET'];
  final password = Platform.environment['CITY6_TEST_DB_PASSWORD'];
  final user =
      Platform.environment['CITY6_TEST_DB_USER'] ?? 'city6_test_runner';
  if (secret == null ||
      secret.length < 32 ||
      password == null ||
      password.isEmpty ||
      args.length != 1) {
    stderr.writeln(
      'Provide isolated test credentials and one challenge ID argument.',
    );
    exitCode = 2;
    return;
  }
  if (!RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  ).hasMatch(args.single)) {
    stderr.writeln('Challenge identifier is invalid.');
    exitCode = 2;
    return;
  }

  Connection? database;
  try {
    database = await Connection.open(
      Endpoint(
        host: '127.0.0.1',
        port: 5433,
        database: 'city6_test',
        username: user,
        password: password,
      ),
      settings: const ConnectionSettings(sslMode: SslMode.disable),
    );
    final identity = await database.execute(
      'SELECT current_database(), current_user, host(inet_server_addr()), '
      'inet_server_port()',
    );
    final row = identity.single;
    if (row[0] != 'city6_test' ||
        row[1] != user ||
        !['127.0.0.1', '::1'].contains(row[2]) ||
        row[3] != 5433) {
      stderr.writeln('Database identity did not match city6_test:5433.');
      exitCode = 2;
      return;
    }
    final challenge = await database.execute(
      Sql.named('''
        SELECT phone_e164 FROM passenger_sms_verification_challenges
        WHERE challenge_id = @id::uuid
          AND status IN ('sending', 'pending', 'send_unknown')
          AND expires_at > clock_timestamp()
      '''),
      parameters: {'id': args.single},
    );
    if (challenge.isEmpty || challenge.single[0] == null) {
      stderr.writeln('No active test challenge was found.');
      exitCode = 2;
      return;
    }
    final phone = challenge.single[0] as String;
    final code = MockVerifyProvider(mockSecret: secret)
        .codeForTesting(phone, args.single);
    stdout.writeln(code);
  } catch (_) {
    stderr.writeln('Could not read the isolated test challenge.');
    exitCode = 1;
  } finally {
    await database?.close();
  }
}
