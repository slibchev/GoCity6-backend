import 'package:postgres/postgres.dart';
import 'package:uuid/uuid.dart';

import 'passenger_authentication_service.dart';
import 'passenger_session_repository.dart';

class PostgresPassengerSessionRepository
    implements
        PassengerSessionRepository,
        PassengerInactiveAccountChecker,
        PassengerSessionChecker {
  PostgresPassengerSessionRepository({
    required this.database,
    DateTime Function()? clock,
  }) : _uuid = const Uuid(),
       _clock = clock ?? DateTime.now;

  final SessionExecutor database;
  final Uuid _uuid;
  final DateTime Function() _clock;

  @override
  Future<PassengerSessionCreateOutcome> createSession({
    required String passengerId,
    required String sessionId,
    required String authMethod,
    required String refreshTokenDigest,
    required DateTime now,
  }) => database.runTx((tx) async {
    final initial = await tx.execute(
      Sql.named('SELECT phone_e164 FROM passengers WHERE id = @id'),
      parameters: {'id': passengerId},
    );
    if (initial.isEmpty) {
      return const PassengerSessionCreateOutcome(
        PassengerSessionCreateResult.notFound,
      );
    }
    final phone = initial.single[0] as String?;
    if (phone != null) await _lockPhone(tx, phone);
    final rows = await tx.execute(
      Sql.named('''
        SELECT id, username, status, phone_e164, phone_verified_at,
               last_meaningful_activity_at
        FROM passengers WHERE id = @id FOR UPDATE
      '''),
      parameters: {'id': passengerId},
    );
    if (rows.isEmpty) {
      return const PassengerSessionCreateOutcome(
        PassengerSessionCreateResult.notFound,
      );
    }
    final row = rows.single.toColumnMap();
    if (row['status'] != 'active') {
      return const PassengerSessionCreateOutcome(
        PassengerSessionCreateResult.inactive,
      );
    }
    final lastActivity = (row['last_meaningful_activity_at'] as DateTime)
        .toUtc();
    if (_isDue(lastActivity, now)) {
      await _deactivateLocked(tx, row, now);
      return const PassengerSessionCreateOutcome(
        PassengerSessionCreateResult.inactive,
      );
    }
    if (await _isRestricted(tx, row['phone_e164'] as String?, now)) {
      return const PassengerSessionCreateOutcome(
        PassengerSessionCreateResult.restricted,
      );
    }
    if (authMethod == 'phone' &&
        (row['phone_e164'] == null || row['phone_verified_at'] == null)) {
      return const PassengerSessionCreateOutcome(
        PassengerSessionCreateResult.inactive,
      );
    }
    await tx.execute(
      Sql.named('''
        UPDATE passengers SET
          last_meaningful_activity_at = GREATEST(last_meaningful_activity_at, @now),
          updated_at = @now
        WHERE id = @id AND status = 'active'
      '''),
      parameters: {'id': passengerId, 'now': now},
    );
    await tx.execute(
      Sql.named('''
        INSERT INTO passenger_sessions (
          session_id, passenger_id, auth_method, current_generation, created_at
        ) VALUES (@sessionId::uuid, @passengerId, @authMethod, 0, @now)
      '''),
      parameters: {
        'sessionId': sessionId,
        'passengerId': passengerId,
        'authMethod': authMethod,
        'now': now,
      },
    );
    await tx.execute(
      Sql.named('''
        INSERT INTO passenger_refresh_token_history (
          token_digest, session_id, generation, issued_at
        ) VALUES (@digest, @sessionId::uuid, 0, @now)
      '''),
      parameters: {
        'digest': refreshTokenDigest,
        'sessionId': sessionId,
        'now': now,
      },
    );
    return PassengerSessionCreateOutcome(
      PassengerSessionCreateResult.created,
      principal: PassengerSessionPrincipal(
        passengerId: passengerId,
        username: row['username'] as String?,
        authMethod: authMethod,
        sessionId: sessionId,
      ),
    );
  });

  @override
  Future<PassengerRefreshInspection?> inspectRefreshToken({
    required String refreshTokenDigest,
  }) => database.run((session) async {
    final rows = await session.execute(
      Sql.named('''
        SELECT s.session_id::text, s.passenger_id, h.generation,
               s.current_generation, h.consumed_at,
               h.consumed_by_request_id::text, s.revoked_at
        FROM passenger_refresh_token_history h
        JOIN passenger_sessions s ON s.session_id = h.session_id
        WHERE h.token_digest = @digest
      '''),
      parameters: {'digest': refreshTokenDigest},
    );
    if (rows.isEmpty) return null;
    final row = rows.single.toColumnMap();
    return PassengerRefreshInspection(
      sessionId: row['session_id'] as String,
      passengerId: row['passenger_id'] as String,
      generation: row['generation'] as int,
      currentGeneration: row['current_generation'] as int,
      consumedAt: (row['consumed_at'] as DateTime?)?.toUtc(),
      consumedByRequestId: row['consumed_by_request_id'] as String?,
      revoked: row['revoked_at'] != null,
    );
  });

  @override
  Future<PassengerRefreshOutcome> rotateRefreshToken({
    required String refreshTokenDigest,
    required String nextRefreshTokenDigest,
    required String refreshRequestId,
    required DateTime now,
  }) => database.runTx((tx) async {
    final initial = await tx.execute(
      Sql.named('''
        SELECT s.session_id::text, s.passenger_id, p.phone_e164
        FROM passenger_refresh_token_history h
        JOIN passenger_sessions s ON s.session_id = h.session_id
        JOIN passengers p ON p.id = s.passenger_id
        WHERE h.token_digest = @digest
      '''),
      parameters: {'digest': refreshTokenDigest},
    );
    if (initial.isEmpty) {
      return const PassengerRefreshOutcome(PassengerRefreshResult.invalid);
    }
    final initialRow = initial.single.toColumnMap();
    final sessionId = initialRow['session_id'] as String;
    final passengerId = initialRow['passenger_id'] as String;
    final phone = initialRow['phone_e164'] as String?;
    if (phone != null) await _lockPhone(tx, phone);

    final passengerRows = await tx.execute(
      Sql.named('''
        SELECT id, username, status, phone_e164, phone_verified_at,
               last_meaningful_activity_at
        FROM passengers WHERE id = @id FOR UPDATE
      '''),
      parameters: {'id': passengerId},
    );
    if (passengerRows.isEmpty) {
      return const PassengerRefreshOutcome(PassengerRefreshResult.invalid);
    }
    final passenger = passengerRows.single.toColumnMap();
    final sessionRows = await tx.execute(
      Sql.named('''
        SELECT auth_method, current_generation, revoked_at
        FROM passenger_sessions
        WHERE session_id = @sessionId::uuid AND passenger_id = @passengerId
        FOR UPDATE
      '''),
      parameters: {'sessionId': sessionId, 'passengerId': passengerId},
    );
    if (sessionRows.isEmpty || sessionRows.single[2] != null) {
      return const PassengerRefreshOutcome(PassengerRefreshResult.invalid);
    }
    final session = sessionRows.single.toColumnMap();
    if (passenger['status'] != 'active') {
      return const PassengerRefreshOutcome(PassengerRefreshResult.inactive);
    }
    final lastActivity = (passenger['last_meaningful_activity_at'] as DateTime)
        .toUtc();
    if (_isDue(lastActivity, now)) {
      await _deactivateLocked(tx, passenger, now);
      return const PassengerRefreshOutcome(PassengerRefreshResult.inactive);
    }
    if (await _isRestricted(tx, passenger['phone_e164'] as String?, now)) {
      return const PassengerRefreshOutcome(PassengerRefreshResult.restricted);
    }

    final tokenRows = await tx.execute(
      Sql.named('''
        SELECT generation, consumed_at, consumed_by_request_id::text
        FROM passenger_refresh_token_history
        WHERE token_digest = @digest AND session_id = @sessionId::uuid
        FOR UPDATE
      '''),
      parameters: {'digest': refreshTokenDigest, 'sessionId': sessionId},
    );
    if (tokenRows.isEmpty) {
      return const PassengerRefreshOutcome(PassengerRefreshResult.invalid);
    }
    final token = tokenRows.single.toColumnMap();
    final generation = token['generation'] as int;
    final currentGeneration = session['current_generation'] as int;
    final tokenConsumedAt = token['consumed_at'] as DateTime?;
    if (tokenConsumedAt == null && generation == currentGeneration) {
      final requestAlreadyUsed = await tx.execute(
        Sql.named('''
          SELECT EXISTS (
            SELECT 1 FROM passenger_refresh_token_history
            WHERE session_id = @sessionId::uuid
              AND consumed_by_request_id = @requestId::uuid
              AND token_digest <> @digest
          )
        '''),
        parameters: {
          'sessionId': sessionId,
          'requestId': refreshRequestId,
          'digest': refreshTokenDigest,
        },
      );
      if (requestAlreadyUsed.single[0] == true) {
        return const PassengerRefreshOutcome(PassengerRefreshResult.conflict);
      }
      await tx.execute(
        Sql.named('''
          UPDATE passenger_refresh_token_history
          SET consumed_at = @now,
              consumed_by_request_id = @requestId::uuid
          WHERE token_digest = @digest AND consumed_at IS NULL
        '''),
        parameters: {
          'now': now,
          'requestId': refreshRequestId,
          'digest': refreshTokenDigest,
        },
      );
      await tx.execute(
        Sql.named('''
          INSERT INTO passenger_refresh_token_history (
            token_digest, session_id, generation, issued_at
          ) VALUES (@nextDigest, @sessionId::uuid, @nextGeneration, @now)
        '''),
        parameters: {
          'nextDigest': nextRefreshTokenDigest,
          'sessionId': sessionId,
          'nextGeneration': currentGeneration + 1,
          'now': now,
        },
      );
      await tx.execute(
        Sql.named('''
          UPDATE passenger_sessions
          SET current_generation = @generation, last_rotated_at = @now
          WHERE session_id = @sessionId::uuid
        '''),
        parameters: {
          'generation': currentGeneration + 1,
          'now': now,
          'sessionId': sessionId,
        },
      );
      return PassengerRefreshOutcome(
        PassengerRefreshResult.rotated,
        principal: _principal(passenger, session, sessionId),
      );
    }

    final previousGenerationRetry = generation == currentGeneration - 1;
    if (tokenConsumedAt != null && previousGenerationRetry) {
      final previousRequestId = token['consumed_by_request_id'] as String?;
      if (previousRequestId == refreshRequestId) {
        final currentToken = await tx.execute(
          Sql.named('''
            SELECT token_digest FROM passenger_refresh_token_history
            WHERE session_id = @sessionId::uuid
              AND generation = @generation AND consumed_at IS NULL
          '''),
          parameters: {'sessionId': sessionId, 'generation': currentGeneration},
        );
        if (currentToken.isNotEmpty &&
            (currentToken.single[0] as String).trim() ==
                nextRefreshTokenDigest) {
          return PassengerRefreshOutcome(
            PassengerRefreshResult.idempotentRetry,
            principal: _principal(passenger, session, sessionId),
          );
        }
        return const PassengerRefreshOutcome(PassengerRefreshResult.invalid);
      }
      return const PassengerRefreshOutcome(PassengerRefreshResult.conflict);
    }

    if (tokenConsumedAt != null && generation < currentGeneration - 1) {
      await tx.execute(
        Sql.named('''
          UPDATE passenger_sessions
          SET revoked_at = @now, revoke_reason = 'refresh_replay'
          WHERE session_id = @sessionId::uuid AND revoked_at IS NULL
        '''),
        parameters: {'now': now, 'sessionId': sessionId},
      );
      return const PassengerRefreshOutcome(PassengerRefreshResult.replayed);
    }
    return const PassengerRefreshOutcome(PassengerRefreshResult.invalid);
  });

  @override
  Future<void> revokeRefreshToken({
    required String refreshTokenDigest,
    required DateTime now,
  }) => database.runTx((tx) async {
    final initial = await tx.execute(
      Sql.named('''
        SELECT s.session_id::text, s.passenger_id, p.phone_e164
        FROM passenger_refresh_token_history h
        JOIN passenger_sessions s ON s.session_id = h.session_id
        JOIN passengers p ON p.id = s.passenger_id
        WHERE h.token_digest = @digest
      '''),
      parameters: {'digest': refreshTokenDigest},
    );
    if (initial.isEmpty) return;
    final row = initial.single.toColumnMap();
    final phone = row['phone_e164'] as String?;
    if (phone != null) await _lockPhone(tx, phone);
    await tx.execute(
      Sql.named('SELECT id FROM passengers WHERE id = @id FOR UPDATE'),
      parameters: {'id': row['passenger_id']},
    );
    await tx.execute(
      Sql.named('''
        UPDATE passenger_sessions
        SET revoked_at = COALESCE(revoked_at, @now),
            revoke_reason = COALESCE(revoke_reason, 'logout')
        WHERE session_id = @sessionId::uuid AND revoked_at IS NULL
      '''),
      parameters: {'now': now, 'sessionId': row['session_id']},
    );
  });

  @override
  Future<bool> isSessionActive({
    required String passengerId,
    required String sessionId,
  }) => database.run((session) async {
    final result = await session.execute(
      Sql.named('''
        SELECT EXISTS (
          SELECT 1 FROM passenger_sessions
          WHERE session_id = @sessionId::uuid
            AND passenger_id = @passengerId
            AND revoked_at IS NULL
        )
      '''),
      parameters: {'sessionId': sessionId, 'passengerId': passengerId},
    );
    return result.single[0] as bool;
  });

  @override
  Future<bool> isPassengerSessionActive({
    required String passengerId,
    required String sessionId,
  }) => isSessionActive(passengerId: passengerId, sessionId: sessionId);

  @override
  Future<PassengerActivityResult> recordActivity({
    required String passengerId,
    required String? sessionId,
    required String eventId,
    required String activityType,
    required DateTime now,
  }) => database.runTx((tx) async {
    final initial = await tx.execute(
      Sql.named('SELECT phone_e164 FROM passengers WHERE id = @id'),
      parameters: {'id': passengerId},
    );
    if (initial.isEmpty) return PassengerActivityResult.inactive;
    final phone = initial.single[0] as String?;
    if (phone != null) await _lockPhone(tx, phone);
    final rows = await tx.execute(
      Sql.named('''
        SELECT id, status, phone_e164, last_meaningful_activity_at
        FROM passengers WHERE id = @id FOR UPDATE
      '''),
      parameters: {'id': passengerId},
    );
    if (rows.isEmpty) return PassengerActivityResult.inactive;
    final passenger = rows.single.toColumnMap();
    if (passenger['status'] != 'active') {
      return PassengerActivityResult.inactive;
    }
    final lastActivity = (passenger['last_meaningful_activity_at'] as DateTime)
        .toUtc();
    if (_isDue(lastActivity, now)) {
      await _deactivateLocked(tx, passenger, now);
      return PassengerActivityResult.inactive;
    }
    if (await _isRestricted(tx, passenger['phone_e164'] as String?, now)) {
      return PassengerActivityResult.restricted;
    }
    if (sessionId != null) {
      final validSession = await tx.execute(
        Sql.named('''
          SELECT EXISTS (
            SELECT 1 FROM passenger_sessions
            WHERE session_id = @sessionId::uuid
              AND passenger_id = @passengerId AND revoked_at IS NULL
          )
        '''),
        parameters: {'sessionId': sessionId, 'passengerId': passengerId},
      );
      if (validSession.single[0] != true) {
        return PassengerActivityResult.invalid;
      }
    }
    final inserted = await tx.execute(
      Sql.named('''
        INSERT INTO passenger_activity_events (
          event_id, passenger_id, session_id, activity_type, recorded_at
        ) VALUES (@eventId::uuid, @passengerId, @sessionId::uuid, @type, @now)
        ON CONFLICT (event_id) DO NOTHING
        RETURNING event_id
      '''),
      parameters: {
        'eventId': eventId,
        'passengerId': passengerId,
        'sessionId': sessionId,
        'type': activityType,
        'now': now,
      },
    );
    if (inserted.isEmpty) {
      final existing = await tx.execute(
        Sql.named('''
          SELECT passenger_id, session_id::text, activity_type
          FROM passenger_activity_events WHERE event_id = @eventId::uuid
        '''),
        parameters: {'eventId': eventId},
      );
      if (existing.isNotEmpty &&
          existing.single[0] == passengerId &&
          existing.single[1] == sessionId &&
          existing.single[2] == activityType) {
        return PassengerActivityResult.duplicate;
      }
      return PassengerActivityResult.invalid;
    }
    await tx.execute(
      Sql.named('''
        UPDATE passengers
        SET last_meaningful_activity_at = GREATEST(last_meaningful_activity_at, @now),
            updated_at = GREATEST(updated_at, @now)
        WHERE id = @id AND status = 'active'
      '''),
      parameters: {'id': passengerId, 'now': now},
    );
    return PassengerActivityResult.recorded;
  });

  @override
  Future<bool> enforceInactivity({
    required String passengerId,
    required DateTime now,
  }) => database.runTx((tx) async {
    final initial = await tx.execute(
      Sql.named('SELECT phone_e164 FROM passengers WHERE id = @id'),
      parameters: {'id': passengerId},
    );
    if (initial.isEmpty) return false;
    final phone = initial.single[0] as String?;
    if (phone != null) await _lockPhone(tx, phone);
    final rows = await tx.execute(
      Sql.named('''
        SELECT id, status, phone_e164, last_meaningful_activity_at
        FROM passengers WHERE id = @id FOR UPDATE
      '''),
      parameters: {'id': passengerId},
    );
    if (rows.isEmpty) return false;
    final row = rows.single.toColumnMap();
    if (row['status'] != 'active') return false;
    if (_isDue((row['last_meaningful_activity_at'] as DateTime).toUtc(), now)) {
      await _deactivateLocked(tx, row, now);
      return false;
    }
    return true;
  });

  @override
  Future<bool> enforcePassengerInactivity(String passengerId) =>
      enforceInactivity(passengerId: passengerId, now: _clock().toUtc());

  @override
  Future<int> deactivateDuePassengers({
    required DateTime now,
    int batchSize = 100,
  }) async {
    // Keep the interface clock for repository parity, but use PostgreSQL's
    // clock for this periodic worker's authoritative expiry decision.
    final candidates = await database.run((session) async {
      final rows = await session.execute(
        Sql.named('''
          WITH database_clock AS MATERIALIZED (
            SELECT clock_timestamp() AS now
          )
          SELECT passengers.id
          FROM passengers CROSS JOIN database_clock
          WHERE passengers.status = 'active'
            AND (((passengers.last_meaningful_activity_at AT TIME ZONE 'UTC')
              + INTERVAL '6 months') AT TIME ZONE 'UTC') <= database_clock.now
          ORDER BY passengers.last_meaningful_activity_at, passengers.id
          LIMIT @limit
        '''),
        parameters: {'limit': batchSize.clamp(1, 1000)},
      );
      return rows.map((row) => row[0] as String).toList(growable: false);
    });
    var count = 0;
    for (final id in candidates) {
      final deactivated = await database.runTx((tx) async {
        final initial = await tx.execute(
          Sql.named('SELECT phone_e164 FROM passengers WHERE id = @id'),
          parameters: {'id': id},
        );
        if (initial.isEmpty) return false;
        final phone = initial.single[0] as String?;
        if (phone != null) await _lockPhone(tx, phone);
        final rows = await tx.execute(
          Sql.named('''
            SELECT id, status, phone_e164, last_meaningful_activity_at
            FROM passengers WHERE id = @id FOR UPDATE
          '''),
          parameters: {'id': id},
        );
        if (rows.isEmpty) return false;
        final row = rows.single.toColumnMap();
        if (row['status'] != 'active') {
          return false;
        }
        // Re-evaluate after acquiring both the phone advisory lock and the
        // Passenger row lock. A foreground activity that committed while this
        // id was in the candidate batch must win over this stale candidate.
        final databaseNowRows = await tx.execute('SELECT clock_timestamp()');
        final databaseNow = (databaseNowRows.single[0] as DateTime).toUtc();
        final dueRows = await tx.execute(
          Sql.named('''
            SELECT (((last_meaningful_activity_at AT TIME ZONE 'UTC')
              + INTERVAL '6 months') AT TIME ZONE 'UTC') <= @now
            FROM passengers
            WHERE id = @id AND status = 'active'
          '''),
          parameters: {'id': id, 'now': databaseNow},
        );
        if (dueRows.isEmpty || dueRows.single[0] != true) return false;
        return _deactivateLocked(tx, row, databaseNow);
      });
      if (deactivated) count++;
    }
    return count;
  }

  Future<bool> _deactivateLocked(
    TxSession tx,
    Map<String, Object?> passenger,
    DateTime now,
  ) async {
    final passengerId = passenger['id'] as String;
    final phone = passenger['phone_e164'] as String?;
    if (phone != null) {
      await tx.execute(
        Sql.named('''
          UPDATE passenger_sms_verification_challenges
          SET status = 'expired', phone_e164 = NULL, resolved_at = @now
          WHERE phone_e164 = @phone
            AND status IN ('sending', 'pending', 'checking', 'send_unknown')
        '''),
        parameters: {'phone': phone, 'now': now},
      );
    }
    await tx.execute(
      Sql.named('''
        UPDATE passenger_sessions
        SET revoked_at = @now, revoke_reason = 'inactivity'
        WHERE passenger_id = @id AND revoked_at IS NULL
      '''),
      parameters: {'id': passengerId, 'now': now},
    );
    final updated = await tx.execute(
      Sql.named('''
        UPDATE passengers
        SET status = 'disabled',
            deactivation_reason = 'inactivity',
            deactivated_at = @now,
            phone_e164 = NULL,
            phone_verified_at = NULL,
            updated_at = @now
        WHERE id = @id AND status = 'active'
          AND ((last_meaningful_activity_at AT TIME ZONE 'UTC')
            + INTERVAL '6 months') AT TIME ZONE 'UTC' <= @now
        RETURNING last_meaningful_activity_at
      '''),
      parameters: {'id': passengerId, 'now': now},
    );
    if (updated.isEmpty) return false;
    await tx.execute(
      Sql.named('''
        INSERT INTO passenger_lifecycle_events (
          event_id, passenger_id, event_type,
          last_meaningful_activity_at, occurred_at
        ) VALUES (@eventId::uuid, @id, 'deactivated_inactivity', @activity, @now)
      '''),
      parameters: {
        'eventId': _uuid.v4(),
        'id': passengerId,
        'activity': updated.single[0],
        'now': now,
      },
    );
    return true;
  }

  Future<void> _lockPhone(TxSession tx, String phone) async {
    await tx.execute(
      Sql.named('SELECT pg_advisory_xact_lock(hashtextextended(@phone, 0))'),
      parameters: {'phone': phone},
    );
  }

  Future<bool> _isRestricted(TxSession tx, String? phone, DateTime now) async {
    if (phone == null) return false;
    final result = await tx.execute(
      Sql.named('''
        SELECT EXISTS (
          SELECT 1 FROM passenger_phone_restrictions
          WHERE phone_e164 = @phone AND lifted_at IS NULL
            AND (expires_at IS NULL OR expires_at > @now)
        )
      '''),
      parameters: {'phone': phone, 'now': now},
    );
    return result.single[0] as bool;
  }

  PassengerSessionPrincipal _principal(
    Map<String, Object?> passenger,
    Map<String, Object?> session,
    String sessionId,
  ) => PassengerSessionPrincipal(
    passengerId: passenger['id'] as String,
    username: passenger['username'] as String?,
    authMethod: session['auth_method'] as String,
    sessionId: sessionId,
  );

  bool _isDue(DateTime lastActivity, DateTime now) =>
      !lastActivity.isAfter(now.toUtc()) &&
      databaseCalendarMonthsAfter(lastActivity, 6).compareTo(now.toUtc()) <= 0;
}

DateTime databaseCalendarMonthsAfter(DateTime date, int months) {
  final utc = date.toUtc();
  final absoluteMonth = utc.year * 12 + (utc.month - 1) + months;
  final year = absoluteMonth ~/ 12;
  final month = absoluteMonth % 12 + 1;
  final lastDay = DateTime.utc(year, month + 1, 0).day;
  final day = utc.day > lastDay ? lastDay : utc.day;
  return DateTime.utc(
    year,
    month,
    day,
    utc.hour,
    utc.minute,
    utc.second,
    utc.millisecond,
    utc.microsecond,
  );
}
