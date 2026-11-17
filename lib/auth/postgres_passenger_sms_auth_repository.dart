import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:postgres/postgres.dart';
import 'package:uuid/uuid.dart';

import 'passenger_sms_auth_repository.dart';

class PostgresPassengerSmsAuthRepository implements PassengerSmsAuthRepository {
  PostgresPassengerSmsAuthRepository({
    required this.database,
    required this.rateLimitSecret,
    DateTime Function()? clock,
  }) : _uuid = const Uuid(),
       _clock = clock ?? DateTime.now;

  final SessionExecutor database;
  final String rateLimitSecret;
  final Uuid _uuid;
  final DateTime Function() _clock;

  @override
  Future<SmsChallengePreparation> prepareChallenge({
    required String challengeId,
    required String phoneE164,
    required String regionCode,
    required String phoneHash,
    required String? ipHash,
  }) => database.runTx((tx) async {
    await _lockPhone(tx, phoneE164);
    await _expireOldChallenges(tx, phoneE164);
    final limited = await _consumeLimits(
      tx,
      phoneHash: phoneHash,
      ipHash: ipHash,
      operation: 'start',
    );
    if (limited) {
      return const SmsChallengePreparation(
        result: SmsPrepareResult.rateLimited,
      );
    }

    final active = await tx.execute(
      Sql.named('''
            SELECT * FROM passenger_sms_verification_challenges
            WHERE phone_e164 = @phone
              AND status IN ('sending', 'pending', 'checking', 'send_unknown')
            ORDER BY created_at DESC
            LIMIT 1
            FOR UPDATE
          '''),
      parameters: {'phone': phoneE164},
    );
    if (active.isNotEmpty) {
      return SmsChallengePreparation(
        result: SmsPrepareResult.existing,
        challenge: _record(active.first.toColumnMap()),
      );
    }

    final suppressed = await _shouldSuppressSms(tx, phoneE164);
    final inserted = await tx.execute(
      Sql.named('''
            INSERT INTO passenger_sms_verification_challenges (
              challenge_id, phone_e164, region_code, status,
              expires_at, last_sent_at, resolved_at
            ) VALUES (
              @id::uuid,
              CASE WHEN @suppressed THEN NULL ELSE @phone END,
              @region,
              CASE WHEN @suppressed THEN 'suppressed' ELSE 'sending' END,
              clock_timestamp() + INTERVAL '10 minutes',
              clock_timestamp(),
              CASE WHEN @suppressed THEN clock_timestamp() ELSE NULL END
            )
            RETURNING *
          '''),
      parameters: {
        'id': challengeId,
        'phone': phoneE164,
        'region': regionCode,
        'suppressed': suppressed,
      },
    );
    final record = _record(inserted.single.toColumnMap());
    await _audit(
      tx,
      challengeId: challengeId,
      phoneHash: phoneHash,
      ipHash: ipHash,
      action: suppressed ? 'send_suppressed' : 'requested',
    );
    return SmsChallengePreparation(
      result: SmsPrepareResult.prepared,
      challenge: record,
      shouldSend: !suppressed,
    );
  });

  @override
  Future<SmsChallengePreparation> prepareResend({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  }) => database.runTx((tx) async {
    final initialRows = await tx.execute(
      Sql.named('''
            SELECT * FROM passenger_sms_verification_challenges
            WHERE challenge_id = @id::uuid
          '''),
      parameters: {'id': challengeId},
    );
    if (initialRows.isEmpty) {
      return const SmsChallengePreparation(result: SmsPrepareResult.notFound);
    }
    final initialRecord = _record(initialRows.single.toColumnMap());
    final phone = initialRecord.phoneE164;
    if (phone == null) {
      return const SmsChallengePreparation(result: SmsPrepareResult.notFound);
    }
    await _lockPhone(tx, phone);
    final rows = await tx.execute(
      Sql.named('''
            SELECT * FROM passenger_sms_verification_challenges
            WHERE challenge_id = @id::uuid
            FOR UPDATE
          '''),
      parameters: {'id': challengeId},
    );
    if (rows.isEmpty) {
      return const SmsChallengePreparation(result: SmsPrepareResult.notFound);
    }
    final record = _record(rows.single.toColumnMap());
    if (record.phoneE164 != phone) {
      return const SmsChallengePreparation(result: SmsPrepareResult.notFound);
    }
    final recordPhoneHash = _hash('phone:$phone');
    final nowResult = await tx.execute('SELECT clock_timestamp()');
    final now = (nowResult.single[0] as DateTime).toUtc();
    if (record.expiresAt.isBefore(now) ||
        record.expiresAt.isAtSameMomentAs(now)) {
      await _resolveChallenge(tx, challengeId, 'expired');
      return const SmsChallengePreparation(result: SmsPrepareResult.notFound);
    }
    if (record.status != SmsChallengeStatus.pending &&
        record.status != SmsChallengeStatus.sending &&
        record.status != SmsChallengeStatus.sendUnknown) {
      return const SmsChallengePreparation(result: SmsPrepareResult.notFound);
    }
    if (record.sendAttempts >= 3) {
      return const SmsChallengePreparation(
        result: SmsPrepareResult.rateLimited,
      );
    }
    final lastSentAt = record.lastSentAt;
    if (lastSentAt != null &&
        now.difference(lastSentAt) < const Duration(seconds: 60)) {
      return SmsChallengePreparation(
        result: SmsPrepareResult.cooldown,
        challenge: record,
      );
    }
    if (await _consumeLimits(
      tx,
      phoneHash: recordPhoneHash,
      ipHash: ipHash,
      operation: 'start',
    )) {
      return const SmsChallengePreparation(
        result: SmsPrepareResult.rateLimited,
      );
    }
    if (await _shouldSuppressSms(tx, phone)) {
      await _resolveChallenge(tx, challengeId, 'suppressed');
      await _audit(
        tx,
        challengeId: challengeId,
        phoneHash: recordPhoneHash,
        ipHash: ipHash,
        action: 'send_suppressed',
      );
      return const SmsChallengePreparation(result: SmsPrepareResult.notFound);
    }
    final updated = await tx.execute(
      Sql.named('''
            UPDATE passenger_sms_verification_challenges
            SET status = 'sending',
                send_attempts = send_attempts + 1,
                last_sent_at = clock_timestamp()
            WHERE challenge_id = @id::uuid
            RETURNING *
          '''),
      parameters: {'id': challengeId},
    );
    await _audit(
      tx,
      challengeId: challengeId,
      phoneHash: recordPhoneHash,
      ipHash: ipHash,
      action: 'resent',
    );
    return SmsChallengePreparation(
      result: SmsPrepareResult.prepared,
      challenge: _record(updated.single.toColumnMap()),
      shouldSend: true,
    );
  });

  @override
  Future<void> finishSend({
    required String challengeId,
    required bool succeeded,
    required bool resultUnknown,
    required String phoneHash,
    required String? ipHash,
  }) => database.runTx((tx) async {
    final status = succeeded
        ? 'pending'
        : resultUnknown
        ? 'send_unknown'
        : 'provider_failed';
    await tx.execute(
      Sql.named('''
            UPDATE passenger_sms_verification_challenges
            SET status = @status,
                phone_e164 = CASE WHEN @resolved THEN NULL ELSE phone_e164 END,
                resolved_at = CASE WHEN @resolved THEN clock_timestamp() ELSE NULL END
            WHERE challenge_id = @id::uuid AND status = 'sending'
          '''),
      parameters: {
        'id': challengeId,
        'status': status,
        'resolved': !succeeded && !resultUnknown,
      },
    );
    if (!succeeded) {
      await _audit(
        tx,
        challengeId: challengeId,
        phoneHash: phoneHash,
        ipHash: ipHash,
        action: resultUnknown ? 'send_unknown' : 'send_failed',
      );
    }
  });

  @override
  Future<SmsVerificationReservation> beginVerification({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  }) => database.runTx((tx) async {
    final initialRows = await tx.execute(
      Sql.named('''
            SELECT * FROM passenger_sms_verification_challenges
            WHERE challenge_id = @id::uuid
          '''),
      parameters: {'id': challengeId},
    );
    if (initialRows.isEmpty) {
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.notFound,
      );
    }
    final initialRecord = _record(initialRows.single.toColumnMap());
    final phone = initialRecord.phoneE164;
    if (phone == null) {
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.notFound,
      );
    }
    await _lockPhone(tx, phone);
    final rows = await tx.execute(
      Sql.named('''
            SELECT * FROM passenger_sms_verification_challenges
            WHERE challenge_id = @id::uuid
            FOR UPDATE
          '''),
      parameters: {'id': challengeId},
    );
    if (rows.isEmpty) {
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.notFound,
      );
    }
    final record = _record(rows.single.toColumnMap());
    if (record.phoneE164 != phone) {
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.notFound,
      );
    }
    final recordPhoneHash = _hash('phone:$phone');
    if (await _consumeLimits(
      tx,
      phoneHash: recordPhoneHash,
      ipHash: ipHash,
      operation: 'verify',
    )) {
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.rateLimited,
      );
    }
    final nowResult = await tx.execute('SELECT clock_timestamp()');
    final now = (nowResult.single[0] as DateTime).toUtc();
    if (record.expiresAt.isBefore(now) ||
        record.expiresAt.isAtSameMomentAs(now)) {
      await _resolveChallenge(tx, challengeId, 'expired');
      await _audit(
        tx,
        challengeId: challengeId,
        phoneHash: recordPhoneHash,
        ipHash: ipHash,
        action: 'verification_expired',
      );
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.expired,
      );
    }
    if (record.verificationAttempts >= 5) {
      await _resolveChallenge(tx, challengeId, 'locked');
      await _audit(
        tx,
        challengeId: challengeId,
        phoneHash: recordPhoneHash,
        ipHash: ipHash,
        action: 'verification_locked',
      );
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.locked,
      );
    }
    if (record.status != SmsChallengeStatus.pending &&
        record.status != SmsChallengeStatus.sending &&
        record.status != SmsChallengeStatus.sendUnknown) {
      return SmsVerificationReservation(
        result: record.status == SmsChallengeStatus.checking
            ? SmsVerificationReservationResult.alreadyUsed
            : SmsVerificationReservationResult.notFound,
      );
    }
    final updated = await tx.execute(
      Sql.named('''
            UPDATE passenger_sms_verification_challenges
            SET status = 'checking',
                verification_attempts = verification_attempts + 1
            WHERE challenge_id = @id::uuid
            RETURNING *
          '''),
      parameters: {'id': challengeId},
    );
    return SmsVerificationReservation(
      result: SmsVerificationReservationResult.reserved,
      challenge: _record(updated.single.toColumnMap()),
    );
  });

  @override
  Future<void> rejectVerification({
    required String challengeId,
    required bool expired,
    required String phoneHash,
    required String? ipHash,
  }) => database.runTx((tx) async {
    final rows = await tx.execute(
      Sql.named('''
            SELECT verification_attempts
            FROM passenger_sms_verification_challenges
            WHERE challenge_id = @id::uuid AND status = 'checking'
            FOR UPDATE
          '''),
      parameters: {'id': challengeId},
    );
    if (rows.isEmpty) return;
    final attempts = rows.single[0] as int;
    final next = expired
        ? 'expired'
        : attempts >= 5
        ? 'locked'
        : 'pending';
    await _resolveChallenge(tx, challengeId, next, resolved: next != 'pending');
    await _audit(
      tx,
      challengeId: challengeId,
      phoneHash: phoneHash,
      ipHash: ipHash,
      action: expired
          ? 'verification_expired'
          : attempts >= 5
          ? 'verification_locked'
          : 'verification_rejected',
    );
  });

  @override
  Future<void> markCheckUnknown({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  }) => database.runTx((tx) async {
    await tx.execute(
      Sql.named('''
        UPDATE passenger_sms_verification_challenges
        SET status = 'check_unknown', phone_e164 = NULL,
            resolved_at = clock_timestamp()
        WHERE challenge_id = @id::uuid AND status = 'checking'
      '''),
      parameters: {'id': challengeId},
    );
    await _audit(
      tx,
      challengeId: challengeId,
      phoneHash: phoneHash,
      ipHash: ipHash,
      action: 'verification_unknown',
    );
  });

  @override
  Future<SmsVerificationCompletionResult> approveVerification({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  }) => database.runTx((tx) async {
    final initialRows = await tx.execute(
      Sql.named('''
            SELECT * FROM passenger_sms_verification_challenges
            WHERE challenge_id = @id::uuid AND status = 'checking'
          '''),
      parameters: {'id': challengeId},
    );
    if (initialRows.isEmpty) {
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.invalid,
      );
    }
    final initialChallenge = _record(initialRows.single.toColumnMap());
    final phone = initialChallenge.phoneE164;
    if (phone == null) {
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.invalid,
      );
    }
    await _lockPhone(tx, phone);
    final inactivityNow = _clock().toUtc();
    final rows = await tx.execute(
      Sql.named('''
            SELECT * FROM passenger_sms_verification_challenges
            WHERE challenge_id = @id::uuid AND status = 'checking'
            FOR UPDATE
          '''),
      parameters: {'id': challengeId},
    );
    if (rows.isEmpty) {
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.invalid,
      );
    }
    final challenge = _record(rows.single.toColumnMap());
    if (challenge.phoneE164 != phone) {
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.invalid,
      );
    }
    final recordPhoneHash = _hash('phone:$phone');
    final nowResult = await tx.execute('SELECT clock_timestamp()');
    final now = (nowResult.single[0] as DateTime).toUtc();
    if (!challenge.expiresAt.isAfter(now)) {
      await _resolveChallenge(tx, challengeId, 'expired');
      await _audit(
        tx,
        challengeId: challengeId,
        phoneHash: recordPhoneHash,
        ipHash: ipHash,
        action: 'verification_expired',
      );
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.invalid,
      );
    }
    if (await _isRestricted(tx, phone)) {
      await _resolveChallenge(tx, challengeId, 'locked');
      await _audit(
        tx,
        challengeId: challengeId,
        phoneHash: recordPhoneHash,
        ipHash: ipHash,
        action: 'verification_restricted',
      );
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.restricted,
      );
    }

    final passengerRows = await tx.execute(
      Sql.named('''
            SELECT id, username, password_hash, status, phone_e164,
                   phone_verified_at, last_meaningful_activity_at
            FROM passengers
            WHERE phone_e164 = @phone
            FOR UPDATE
          '''),
      parameters: {'phone': phone},
    );
    String? passengerId;
    String? username;
    var mayCreateNewPassenger = passengerRows.isEmpty;
    if (passengerRows.isNotEmpty) {
      final row = passengerRows.single.toColumnMap();
      if (row['status'] == 'active' && row['phone_verified_at'] != null) {
        final lastActivity = (row['last_meaningful_activity_at'] as DateTime)
            .toUtc();
        if (_isInactivityDue(lastActivity, inactivityNow)) {
          await _deactivatePassengerForInactivity(tx, row, inactivityNow);
          mayCreateNewPassenger = true;
        } else {
          passengerId = row['id'] as String;
          username = row['username'] as String?;
        }
      }
    }
    if (passengerId == null && mayCreateNewPassenger) {
      passengerId = _uuid.v4();
      await tx.execute(
        Sql.named('''
              INSERT INTO passengers (
                id, username, password_hash, status,
                phone_e164, phone_verified_at, last_meaningful_activity_at
              ) VALUES (
                @id, NULL, NULL, 'active', @phone, @now, @now
              )
            '''),
        parameters: {'id': passengerId, 'phone': phone, 'now': now},
      );
    }

    if (passengerId == null) {
      await _resolveChallenge(tx, challengeId, 'locked');
      await _audit(
        tx,
        challengeId: challengeId,
        phoneHash: recordPhoneHash,
        ipHash: ipHash,
        action: 'verification_identity_conflict',
      );
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.conflict,
      );
    }

    await _resolveChallenge(tx, challengeId, 'consumed');
    await _audit(
      tx,
      challengeId: challengeId,
      passengerId: passengerId,
      phoneHash: recordPhoneHash,
      ipHash: ipHash,
      action: 'verification_approved',
    );
    return SmsVerificationCompletionResult(
      SmsVerificationCompletion.authenticated,
      passengerId: passengerId,
      username: username,
    );
  });

  Future<void> _deactivatePassengerForInactivity(
    TxSession tx,
    Map<String, Object?> passenger,
    DateTime now,
  ) async {
    final passengerId = passenger['id'] as String;
    final oldPhone = passenger['phone_e164'] as String;

    // The caller already holds the phone advisory lock and passenger row lock.
    // Invalidate other outstanding challenges for the old identity first.
    await tx.execute(
      Sql.named('''
        UPDATE passenger_sms_verification_challenges
        SET status = 'expired', phone_e164 = NULL, resolved_at = @now
        WHERE phone_e164 = @phone
          AND status IN ('sending', 'pending', 'checking', 'send_unknown')
      '''),
      parameters: {'phone': oldPhone, 'now': now},
    );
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
    if (updated.isEmpty) return;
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
  }

  bool _isInactivityDue(DateTime lastActivity, DateTime now) {
    final utc = lastActivity.toUtc();
    final absoluteMonth = utc.year * 12 + utc.month - 1 + 6;
    final year = absoluteMonth ~/ 12;
    final month = absoluteMonth % 12 + 1;
    final lastDay = DateTime.utc(year, month + 1, 0).day;
    final dueAt = DateTime.utc(
      year,
      month,
      utc.day > lastDay ? lastDay : utc.day,
      utc.hour,
      utc.minute,
      utc.second,
      utc.millisecond,
      utc.microsecond,
    );
    return !utc.isAfter(now) && !dueAt.isAfter(now);
  }

  Future<void> _lockPhone(TxSession tx, String phone) async {
    await tx.execute(
      Sql.named('SELECT pg_advisory_xact_lock(hashtextextended(@phone, 0))'),
      parameters: {'phone': phone},
    );
  }

  Future<bool> _isRestricted(TxSession tx, String phone) async {
    final result = await tx.execute(
      Sql.named('''
        SELECT EXISTS (
          SELECT 1 FROM passenger_phone_restrictions
          WHERE phone_e164 = @phone
            AND lifted_at IS NULL
            AND (expires_at IS NULL OR expires_at > clock_timestamp())
        )
      '''),
      parameters: {'phone': phone},
    );
    return result.single[0] as bool;
  }

  Future<bool> _shouldSuppressSms(TxSession tx, String phone) async {
    final restricted = await _isRestricted(tx, phone);
    if (restricted) return true;
    final account = await tx.execute(
      Sql.named('''
        SELECT EXISTS (
          SELECT 1 FROM passengers
          WHERE phone_e164 = @phone
            AND (status <> 'active' OR phone_verified_at IS NULL)
        )
      '''),
      parameters: {'phone': phone},
    );
    return account.single[0] as bool;
  }

  Future<bool> _consumeLimits(
    TxSession tx, {
    required String phoneHash,
    required String? ipHash,
    required String operation,
  }) async {
    await tx.execute(
      "DELETE FROM passenger_sms_rate_limit_buckets "
      "WHERE window_started_at < clock_timestamp() - INTERVAL '2 days'",
    );
    final isVerify = operation == 'verify';
    final phoneHourly = await _incrementBucket(
      tx,
      scope: isVerify ? 'phone_verify_hour' : 'phone_hour',
      subjectHash: phoneHash,
      seconds: 3600,
    );
    final phoneDaily = await _incrementBucket(
      tx,
      scope: isVerify ? 'phone_verify_day' : 'phone_day',
      subjectHash: phoneHash,
      seconds: 86400,
    );
    final ipHourly = await _incrementBucket(
      tx,
      scope: isVerify ? 'ip_verify_hour' : 'ip_hour',
      subjectHash: ipHash ?? phoneHash,
      seconds: 3600,
    );
    final ipDaily = await _incrementBucket(
      tx,
      scope: isVerify ? 'ip_verify_day' : 'ip_day',
      subjectHash: ipHash ?? phoneHash,
      seconds: 86400,
    );
    final globalHourly = await _incrementBucket(
      tx,
      scope: isVerify ? 'global_verify_hour' : 'global_hour',
      subjectHash: _hash('global:sms'),
      seconds: 3600,
    );
    return isVerify
        ? phoneHourly > 10 ||
              phoneDaily > 20 ||
              ipHourly > 60 ||
              ipDaily > 300 ||
              globalHourly > 2000
        : phoneHourly > 3 ||
              phoneDaily > 8 ||
              ipHourly > 12 ||
              ipDaily > 60 ||
              globalHourly > 500;
  }

  Future<int> _incrementBucket(
    TxSession tx, {
    required String scope,
    required String subjectHash,
    required int seconds,
  }) async {
    final result = await tx.execute(
      Sql.named('''
        INSERT INTO passenger_sms_rate_limit_buckets (
          limit_scope, subject_hash, window_started_at, request_count
        ) VALUES (
          @scope, @subject,
          to_timestamp(
            floor(extract(epoch FROM clock_timestamp()) / @seconds) * @seconds
          ),
          1
        )
        ON CONFLICT (limit_scope, subject_hash, window_started_at)
        DO UPDATE SET
          request_count = passenger_sms_rate_limit_buckets.request_count + 1,
          updated_at = clock_timestamp()
        RETURNING request_count
      '''),
      parameters: {'scope': scope, 'subject': subjectHash, 'seconds': seconds},
    );
    return result.single[0] as int;
  }

  Future<void> _expireOldChallenges(TxSession tx, String phone) async {
    await tx.execute(
      Sql.named('''
        UPDATE passenger_sms_verification_challenges
        SET status = 'expired', phone_e164 = NULL,
            resolved_at = clock_timestamp()
        WHERE phone_e164 = @phone
          AND status IN ('sending', 'pending', 'checking', 'send_unknown')
          AND expires_at <= clock_timestamp()
      '''),
      parameters: {'phone': phone},
    );
  }

  Future<void> _resolveChallenge(
    TxSession tx,
    String id,
    String status, {
    bool resolved = true,
  }) async {
    await tx.execute(
      Sql.named('''
        UPDATE passenger_sms_verification_challenges
        SET status = @status,
            phone_e164 = CASE WHEN @resolved THEN NULL ELSE phone_e164 END,
            resolved_at = CASE WHEN @resolved THEN clock_timestamp() ELSE NULL END
        WHERE challenge_id = @id::uuid
      '''),
      parameters: {'id': id, 'status': status, 'resolved': resolved},
    );
  }

  Future<void> _audit(
    TxSession tx, {
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
    required String action,
    String? passengerId,
  }) async {
    await tx.execute(
      Sql.named('''
        INSERT INTO passenger_phone_verification_audit (
          challenge_id, passenger_id, phone_hash, ip_hash, action
        ) VALUES (@challenge::uuid, @passenger, @phoneHash, @ipHash, @action)
      '''),
      parameters: {
        'challenge': challengeId,
        'passenger': passengerId,
        'phoneHash': phoneHash,
        'ipHash': ipHash,
        'action': action,
      },
    );
  }

  SmsChallengeRecord _record(Map<String, Object?> row) => SmsChallengeRecord(
    id: _uuidString(row['challenge_id']),
    phoneE164: row['phone_e164'] as String?,
    regionCode: (row['region_code'] as String).trim(),
    status: _status(row['status'] as String),
    expiresAt: (row['expires_at'] as DateTime).toUtc(),
    lastSentAt: (row['last_sent_at'] as DateTime?)?.toUtc(),
    sendAttempts: row['send_attempts'] as int,
    verificationAttempts: row['verification_attempts'] as int,
  );

  String _uuidString(Object? value) {
    final raw = switch (value) {
      UuidValue uuidValue => uuidValue.uuid,
      String uuidString => uuidString,
      _ => null,
    };
    if (raw == null ||
        !RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
        ).hasMatch(raw)) {
      throw const FormatException(
        'PostgreSQL returned an invalid SMS challenge UUID.',
      );
    }
    return raw.toLowerCase();
  }

  SmsChallengeStatus _status(String value) => switch (value) {
    'sending' => SmsChallengeStatus.sending,
    'pending' => SmsChallengeStatus.pending,
    'checking' => SmsChallengeStatus.checking,
    'send_unknown' => SmsChallengeStatus.sendUnknown,
    'check_unknown' => SmsChallengeStatus.checkUnknown,
    'consumed' => SmsChallengeStatus.consumed,
    'expired' => SmsChallengeStatus.expired,
    'locked' => SmsChallengeStatus.locked,
    'suppressed' => SmsChallengeStatus.suppressed,
    _ => SmsChallengeStatus.providerFailed,
  };

  String _hash(String value) => Hmac(
    sha256,
    utf8.encode(rateLimitSecret),
  ).convert(utf8.encode(value)).toString();
}
