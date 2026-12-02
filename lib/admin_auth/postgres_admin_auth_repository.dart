import 'package:postgres/postgres.dart';

import 'admin_auth_models.dart';
import 'admin_auth_repository.dart';

final class PostgresAdminAuthRepository implements AdminAuthRepository {
  const PostgresAdminAuthRepository({required this.database});

  final Pool database;

  Future<bool> isSchemaReady() async {
    final rows = await database.execute('''
      SELECT to_regclass('public.admin_accounts') IS NOT NULL,
             to_regclass('public.admin_sessions') IS NOT NULL,
             to_regclass('public.admin_audit_events') IS NOT NULL,
             has_schema_privilege(current_user, 'public', 'USAGE'),
             CASE WHEN to_regclass('public.admin_accounts') IS NULL THEN false
               ELSE has_table_privilege(current_user, 'public.admin_accounts', 'SELECT')
                 AND has_table_privilege(current_user, 'public.admin_accounts', 'INSERT')
                 AND has_table_privilege(current_user, 'public.admin_accounts', 'UPDATE')
             END,
             CASE WHEN to_regclass('public.admin_sessions') IS NULL THEN false
               ELSE has_table_privilege(current_user, 'public.admin_sessions', 'SELECT')
                 AND has_table_privilege(current_user, 'public.admin_sessions', 'INSERT')
                 AND has_table_privilege(current_user, 'public.admin_sessions', 'UPDATE')
             END,
             CASE WHEN to_regclass('public.admin_audit_events') IS NULL THEN false
               ELSE has_table_privilege(current_user, 'public.admin_audit_events', 'INSERT')
                 AND has_sequence_privilege(
                   current_user,
                   'public.admin_audit_events_event_id_seq',
                   'USAGE'
                 )
             END
    ''');
    return rows.length == 1 && rows.single.every((value) => value == true);
  }

  @override
  Future<AdminAccount?> findAccountByNormalizedUsername(String username) async {
    final rows = await database.execute(
      Sql.named('''
        SELECT id, username, username_normalized, password_hash
        FROM admin_accounts
        WHERE username_normalized = @username
      '''),
      parameters: {'username': username},
    );
    if (rows.isEmpty) return null;
    final row = rows.single.toColumnMap();
    return AdminAccount(
      id: row['id'] as int,
      username: row['username'] as String,
      usernameNormalized: row['username_normalized'] as String,
      passwordHash: row['password_hash'] as String,
    );
  }

  @override
  Future<AdminSessionPrincipal?> findActiveSessionByTokenDigest(
    String tokenDigest,
  ) async => database.runTx((tx) async {
    final rows = await tx.execute(
      Sql.named('''
        UPDATE admin_sessions AS sessions
        SET last_seen_at = clock_timestamp()
        FROM admin_accounts AS accounts
        WHERE sessions.token_digest = @digest
          AND sessions.revoked_at IS NULL
          AND accounts.id = sessions.admin_id
        RETURNING sessions.admin_id, accounts.username,
                  sessions.session_id
      '''),
      parameters: {'digest': tokenDigest},
    );
    if (rows.isEmpty) return null;
    final row = rows.single.toColumnMap();
    return AdminSessionPrincipal(
      adminId: row['admin_id'] as int,
      username: row['username'] as String,
      sessionId: row['session_id'].toString(),
    );
  });

  @override
  Future<bool> createSession({
    required String sessionId,
    required int adminId,
    required String tokenDigest,
    required String expectedPasswordHash,
    required DateTime createdAt,
  }) async => database.runTx((tx) async {
    // Serializes login with password recovery. A login that verified an old
    // hash cannot create a session after recovery revokes all prior sessions.
    final accountRows = await tx.execute(
      Sql.named('''
          SELECT id FROM admin_accounts
          WHERE id = @adminId AND password_hash = @passwordHash
          FOR UPDATE
        '''),
      parameters: {'adminId': adminId, 'passwordHash': expectedPasswordHash},
    );
    if (accountRows.isEmpty) return false;
    await tx.execute(
      Sql.named('''
          INSERT INTO admin_sessions (
            session_id, admin_id, token_digest, created_at, last_seen_at
          ) VALUES (@sessionId::uuid, @adminId, @digest, @createdAt, @createdAt)
        '''),
      parameters: {
        'sessionId': sessionId,
        'adminId': adminId,
        'digest': tokenDigest,
        'createdAt': createdAt,
      },
    );
    await tx.execute(
      Sql.named('''
          INSERT INTO admin_audit_events (
            event_type, admin_id, session_id, occurred_at
          ) VALUES ('login_succeeded', @adminId, @sessionId::uuid, @createdAt)
        '''),
      parameters: {
        'adminId': adminId,
        'sessionId': sessionId,
        'createdAt': createdAt,
      },
    );
    return true;
  });

  @override
  Future<void> recordLoginFailure({required DateTime occurredAt}) async {
    await database.execute(
      Sql.named('''
        INSERT INTO admin_audit_events (event_type, occurred_at)
        VALUES ('login_failed', @occurredAt)
      '''),
      parameters: {'occurredAt': occurredAt},
    );
  }

  @override
  Future<bool> createInitialAdmin({
    required String username,
    required String usernameNormalized,
    required String passwordHash,
    required DateTime createdAt,
  }) async => database.runTx((tx) async {
    final rows = await tx.execute(
      Sql.named('''
        INSERT INTO admin_accounts (
          id, username, username_normalized, password_hash,
          created_at, updated_at, password_changed_at
        ) VALUES (1, @username, @normalized, @passwordHash,
                  @createdAt, @createdAt, @createdAt)
        ON CONFLICT DO NOTHING
        RETURNING id
      '''),
      parameters: {
        'username': username,
        'normalized': usernameNormalized,
        'passwordHash': passwordHash,
        'createdAt': createdAt,
      },
    );
    if (rows.isEmpty) return false;
    await tx.execute(
      Sql.named('''
        INSERT INTO admin_audit_events (
          event_type, admin_id, occurred_at
        ) VALUES ('account_bootstrapped', 1, @occurredAt)
      '''),
      parameters: {'occurredAt': createdAt},
    );
    return true;
  });

  @override
  Future<bool> recoverAdminPassword({
    required String passwordHash,
    required DateTime recoveredAt,
  }) async => database.runTx((tx) async {
    final rows = await tx.execute(
      Sql.named('''
        UPDATE admin_accounts
        SET password_hash = @passwordHash,
            password_changed_at = @recoveredAt,
            updated_at = @recoveredAt
        WHERE id = 1
        RETURNING id
      '''),
      parameters: {'passwordHash': passwordHash, 'recoveredAt': recoveredAt},
    );
    if (rows.isEmpty) return false;
    await tx.execute(
      Sql.named('''
        UPDATE admin_sessions
        SET revoked_at = @recoveredAt, revoke_reason = 'password_recovery'
        WHERE admin_id = 1 AND revoked_at IS NULL
      '''),
      parameters: {'recoveredAt': recoveredAt},
    );
    await tx.execute(
      Sql.named('''
        INSERT INTO admin_audit_events (
          event_type, admin_id, occurred_at
        ) VALUES ('password_recovered', 1, @occurredAt)
      '''),
      parameters: {'occurredAt': recoveredAt},
    );
    return true;
  });

  @override
  Future<AdminSessionRevocationResult> revokeSessionByTokenDigest({
    required String tokenDigest,
    required DateTime revokedAt,
  }) async => database.runTx((tx) async {
    final rows = await tx.execute(
      Sql.named('''
        UPDATE admin_sessions
        SET revoked_at = @revokedAt, revoke_reason = 'logout'
        WHERE token_digest = @digest AND revoked_at IS NULL
        RETURNING admin_id, session_id
      '''),
      parameters: {'digest': tokenDigest, 'revokedAt': revokedAt},
    );
    if (rows.isEmpty) return AdminSessionRevocationResult.notFound;
    final row = rows.single.toColumnMap();
    await tx.execute(
      Sql.named('''
        INSERT INTO admin_audit_events (
          event_type, admin_id, session_id, occurred_at
        ) VALUES ('session_logged_out', @adminId, @sessionId::uuid, @occurredAt)
      '''),
      parameters: {
        'adminId': row['admin_id'],
        'sessionId': row['session_id'].toString(),
        'occurredAt': revokedAt,
      },
    );
    return AdminSessionRevocationResult.revoked;
  });

  @override
  Future<bool> revokeSessionById({
    required String sessionId,
    required DateTime revokedAt,
    required String reason,
  }) async => database.runTx((tx) async {
    final rows = await tx.execute(
      Sql.named('''
        UPDATE admin_sessions
        SET revoked_at = @revokedAt, revoke_reason = 'administrative'
        WHERE session_id = @sessionId::uuid AND revoked_at IS NULL
        RETURNING admin_id
      '''),
      parameters: {'sessionId': sessionId, 'revokedAt': revokedAt},
    );
    if (rows.isEmpty) return false;
    await tx.execute(
      Sql.named('''
        INSERT INTO admin_audit_events (
          event_type, admin_id, session_id, occurred_at
        ) VALUES ('session_revoked', @adminId, @sessionId::uuid, @occurredAt)
      '''),
      parameters: {
        'adminId': rows.single[0],
        'sessionId': sessionId,
        'occurredAt': revokedAt,
      },
    );
    return true;
  });
}
