import 'dart:io';

import 'package:gocity6_backend/admin_auth/admin_auth_models.dart';
import 'package:gocity6_backend/admin_auth/postgres_admin_auth_repository.dart';
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';

void main() {
  const fixtureUsername = 'admin-auth-integration-fixture';
  const fixtureHash =
      r'$argon2id$v=19$m=19456,t=2,p=1$AAAAAAAAAAAAAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
  const fixtureSessionId = '93b1a348-2b9f-4509-9b41-79a5cfb905f3';
  final fixtureDigest = 'a' * 64;

  if (Platform.environment['CITY6_ADMIN_TEST_INTEGRATION'] != '1') {
    test(
      'Admin PostgreSQL integration is opt-in and targets only city6_integration_test',
      () {},
      skip: 'Set explicit Admin integration-test environment after review.',
    );
    return;
  }

  final environment = Platform.environment;
  final host = environment['CITY6_ADMIN_TEST_DB_HOST'];
  final port = environment['CITY6_ADMIN_TEST_DB_PORT'];
  final databaseName = environment['CITY6_ADMIN_TEST_DB_NAME'];
  final username = environment['CITY6_ADMIN_TEST_DB_USER'];
  final password = environment['CITY6_ADMIN_TEST_DB_PASSWORD'];
  final expectedSystemIdentifier =
      environment['CITY6_ADMIN_TEST_SYSTEM_IDENTIFIER'];
  if (host != '127.0.0.1' ||
      port != '5433' ||
      databaseName != 'city6_integration_test' ||
      username != 'city6_integration_test_runner' ||
      expectedSystemIdentifier != '7707046228970630676' ||
      password == null ||
      password.isEmpty) {
    test('Admin PostgreSQL integration rejects any non-isolated target', () {
      fail('Admin PostgreSQL integration target configuration is incomplete.');
    });
    return;
  }
  final checkedHost = host!;
  final checkedDatabaseName = databaseName!;
  final checkedUsername = username!;
  final checkedPassword = password;
  final checkedSystemIdentifier = expectedSystemIdentifier!;

  late Pool database;
  late PostgresAdminAuthRepository repository;
  var fixtureCreated = false;
  var databaseOpened = false;

  setUpAll(() async {
    database = Pool.withEndpoints([
      Endpoint(
        host: checkedHost,
        port: 5433,
        database: checkedDatabaseName,
        username: checkedUsername,
        password: checkedPassword,
      ),
    ], settings: PoolSettings(sslMode: SslMode.disable, maxConnectionCount: 2));
    databaseOpened = true;
    final identity = await database.execute('''
      SELECT current_database(), current_user, host(inet_server_addr()),
             inet_server_port(), (SELECT system_identifier::text
                                  FROM pg_control_system())
    ''');
    final row = identity.single;
    if (row[0] != checkedDatabaseName ||
        row[1] != checkedUsername ||
        row[2] != checkedHost ||
        row[3] != 5433 ||
        row[4].toString() != checkedSystemIdentifier) {
      fail('Admin PostgreSQL identity check failed before fixture writes.');
    }
    repository = PostgresAdminAuthRepository(database: database);
    if (!await repository.isSchemaReady()) {
      fail('Admin migration 029 is not present in the isolated test database.');
    }
    final existing = await database.execute('''
      SELECT
        (SELECT count(*) FROM admin_accounts) +
        (SELECT count(*) FROM admin_sessions) +
        (SELECT count(*) FROM admin_audit_events)
    ''');
    if (existing.single[0].toString() != '0') {
      fail('Admin integration database is not empty; refusing fixture writes.');
    }
  });

  tearDownAll(() async {
    if (fixtureCreated) {
      await database.runTx((tx) async {
        await tx.execute(
          Sql.named('''
            DELETE FROM admin_audit_events
            WHERE admin_id = 1 OR session_id = @sessionId::uuid
          '''),
          parameters: {'sessionId': fixtureSessionId},
        );
        await tx.execute(
          Sql.named('''
            DELETE FROM admin_sessions
            WHERE session_id = @sessionId::uuid
              AND token_digest = @digest
              AND admin_id = 1
          '''),
          parameters: {'sessionId': fixtureSessionId, 'digest': fixtureDigest},
        );
        await tx.execute(
          Sql.named('''
            DELETE FROM admin_accounts
            WHERE id = 1 AND username_normalized = @username
          '''),
          parameters: {'username': fixtureUsername},
        );
      });
    }
    if (databaseOpened) await database.close();
  });

  test(
    'PostgreSQL persists Admin account, session, logout and audit atomically',
    () async {
      expect(await repository.isSchemaReady(), isTrue);
      expect(
        await repository.createInitialAdmin(
          username: 'Admin-auth-integration-fixture',
          usernameNormalized: fixtureUsername,
          passwordHash: fixtureHash,
          createdAt: DateTime.utc(2026, 12, 1),
        ),
        isTrue,
      );
      fixtureCreated = true;
      final account = await repository.findAccountByNormalizedUsername(
        fixtureUsername,
      );
      expect(account?.id, 1);
      expect(account?.username, 'Admin-auth-integration-fixture');
      expect(
        await repository.createSession(
          sessionId: fixtureSessionId,
          adminId: 1,
          tokenDigest: fixtureDigest,
          expectedPasswordHash: fixtureHash,
          createdAt: DateTime.utc(2026, 12, 1),
        ),
        isTrue,
      );
      final restored = await repository.findActiveSessionByTokenDigest(
        fixtureDigest,
      );
      expect(restored?.sessionId, fixtureSessionId);
      expect(
        await repository.revokeSessionByTokenDigest(
          tokenDigest: fixtureDigest,
          revokedAt: DateTime.utc(2026, 12, 1, 1),
        ),
        AdminSessionRevocationResult.revoked,
      );
      expect(
        await repository.findActiveSessionByTokenDigest(fixtureDigest),
        isNull,
      );
      final duplicate = await repository.createInitialAdmin(
        username: 'Other',
        usernameNormalized: 'other',
        passwordHash: fixtureHash,
        createdAt: DateTime.utc(2026, 12, 1),
      );
      expect(duplicate, isFalse);
    },
  );
}
