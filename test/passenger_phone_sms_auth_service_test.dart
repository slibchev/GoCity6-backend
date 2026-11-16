import 'dart:async';

import 'package:gocity6_backend/auth/passenger_phone_sms_auth_service.dart';
import 'package:gocity6_backend/auth/passenger_sms_auth_repository.dart';
import 'package:gocity6_backend/auth/passenger_sms_verification_provider.dart';
import 'package:test/test.dart';

class _MemorySmsRepository implements PassengerSmsAuthRepository {
  final Map<String, SmsChallengeRecord> challenges = {};
  final Map<String, String> passengerByPhone = {};
  final Set<String> restrictedPhones = {};
  final Set<String> disabledPhones = {};
  final Set<String> unverifiedAssignedPhones = {};
  bool forceRateLimited = false;
  int _nextPassengerId = 1;
  void makeResendAvailable(String challengeId) {
    final record = challenges[challengeId]!;
    challenges[challengeId] = _replace(
      record,
      lastSentAt: DateTime.now().toUtc().subtract(const Duration(minutes: 2)),
    );
  }

  void expireChallenge(String challengeId) {
    final record = challenges[challengeId]!;
    challenges[challengeId] = _replace(
      record,
      expiresAt: DateTime.now().toUtc().subtract(const Duration(seconds: 1)),
    );
  }

  void setStatus(String challengeId, SmsChallengeStatus status) {
    challenges[challengeId] = _replace(
      challenges[challengeId]!,
      status: status,
    );
  }

  @override
  Future<SmsChallengePreparation> prepareChallenge({
    required String challengeId,
    required String phoneE164,
    required String regionCode,
    required String phoneHash,
    required String? ipHash,
  }) async {
    if (forceRateLimited) {
      return const SmsChallengePreparation(
        result: SmsPrepareResult.rateLimited,
      );
    }
    for (final challenge in challenges.values) {
      if (challenge.phoneE164 == phoneE164 &&
          const {
            SmsChallengeStatus.pending,
            SmsChallengeStatus.sending,
            SmsChallengeStatus.sendUnknown,
            SmsChallengeStatus.checking,
          }.contains(challenge.status)) {
        return SmsChallengePreparation(
          result: SmsPrepareResult.existing,
          challenge: challenge,
        );
      }
    }
    final suppressed =
        restrictedPhones.contains(phoneE164) ||
        disabledPhones.contains(phoneE164) ||
        unverifiedAssignedPhones.contains(phoneE164);
    final record = SmsChallengeRecord(
      id: challengeId,
      phoneE164: suppressed ? null : phoneE164,
      regionCode: regionCode,
      status: suppressed
          ? SmsChallengeStatus.suppressed
          : SmsChallengeStatus.sending,
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 10)),
      lastSentAt: DateTime.now().toUtc(),
      sendAttempts: 1,
      verificationAttempts: 0,
    );
    challenges[challengeId] = record;
    return SmsChallengePreparation(
      result: SmsPrepareResult.prepared,
      challenge: record,
      shouldSend: !suppressed,
    );
  }

  @override
  Future<SmsChallengePreparation> prepareResend({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  }) async {
    final record = challenges[challengeId];
    if (record == null ||
        record.status != SmsChallengeStatus.pending &&
            record.status != SmsChallengeStatus.sendUnknown) {
      return const SmsChallengePreparation(result: SmsPrepareResult.notFound);
    }
    if (DateTime.now().toUtc().difference(record.lastSentAt!) <
        const Duration(seconds: 60)) {
      return SmsChallengePreparation(
        result: SmsPrepareResult.cooldown,
        challenge: record,
      );
    }
    if (record.sendAttempts >= 3) {
      return const SmsChallengePreparation(
        result: SmsPrepareResult.rateLimited,
      );
    }
    final updated = _replace(
      record,
      status: SmsChallengeStatus.sending,
      sendAttempts: record.sendAttempts + 1,
      lastSentAt: DateTime.now().toUtc(),
    );
    return SmsChallengePreparation(
      result: SmsPrepareResult.prepared,
      challenge: updated,
      shouldSend: true,
    );
  }

  @override
  Future<void> finishSend({
    required String challengeId,
    required bool succeeded,
    required bool resultUnknown,
    required String phoneHash,
    required String? ipHash,
  }) async {
    final record = challenges[challengeId]!;
    challenges[challengeId] = _replace(
      record,
      status: succeeded
          ? SmsChallengeStatus.pending
          : resultUnknown
          ? SmsChallengeStatus.sendUnknown
          : SmsChallengeStatus.providerFailed,
    );
  }

  @override
  Future<SmsVerificationReservation> beginVerification({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  }) async {
    final record = challenges[challengeId];
    if (record == null) {
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.notFound,
      );
    }
    if (record.expiresAt.isBefore(DateTime.now().toUtc())) {
      challenges[challengeId] = _replace(
        record,
        status: SmsChallengeStatus.expired,
      );
      return const SmsVerificationReservation(
        result: SmsVerificationReservationResult.expired,
      );
    }
    if (record.verificationAttempts >= 5) {
      challenges[challengeId] = _replace(
        record,
        status: SmsChallengeStatus.locked,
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
    final checking = _replace(
      record,
      status: SmsChallengeStatus.checking,
      verificationAttempts: record.verificationAttempts + 1,
    );
    challenges[challengeId] = checking;
    return SmsVerificationReservation(
      result: SmsVerificationReservationResult.reserved,
      challenge: checking,
    );
  }

  @override
  Future<void> rejectVerification({
    required String challengeId,
    required bool expired,
    required String phoneHash,
    required String? ipHash,
  }) async {
    final record = challenges[challengeId]!;
    challenges[challengeId] = _replace(
      record,
      status: expired
          ? SmsChallengeStatus.expired
          : record.verificationAttempts >= 5
          ? SmsChallengeStatus.locked
          : SmsChallengeStatus.pending,
    );
  }

  @override
  Future<void> markCheckUnknown({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  }) async {
    final record = challenges[challengeId]!;
    if (record.status == SmsChallengeStatus.checking) {
      challenges[challengeId] = _replace(
        record,
        status: SmsChallengeStatus.checkUnknown,
      );
    }
  }

  @override
  Future<SmsVerificationCompletionResult> approveVerification({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  }) async {
    final record = challenges[challengeId];
    if (record == null || record.status != SmsChallengeStatus.checking) {
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.invalid,
      );
    }
    if (restrictedPhones.contains(record.phoneE164)) {
      challenges[challengeId] = _replace(
        record,
        status: SmsChallengeStatus.locked,
      );
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.restricted,
      );
    }
    if (disabledPhones.contains(record.phoneE164) ||
        unverifiedAssignedPhones.contains(record.phoneE164)) {
      challenges[challengeId] = _replace(
        record,
        status: SmsChallengeStatus.locked,
      );
      return const SmsVerificationCompletionResult(
        SmsVerificationCompletion.conflict,
      );
    }
    final passengerId = passengerByPhone.putIfAbsent(
      record.phoneE164!,
      () => 'passenger-${_nextPassengerId++}',
    );
    challenges[challengeId] = _replace(
      record,
      status: SmsChallengeStatus.consumed,
    );
    return SmsVerificationCompletionResult(
      SmsVerificationCompletion.authenticated,
      passengerId: passengerId,
    );
  }

  SmsChallengeRecord _replace(
    SmsChallengeRecord record, {
    SmsChallengeStatus? status,
    DateTime? expiresAt,
    DateTime? lastSentAt,
    int? sendAttempts,
    int? verificationAttempts,
  }) {
    final value = SmsChallengeRecord(
      id: record.id,
      phoneE164: record.phoneE164,
      regionCode: record.regionCode,
      status: status ?? record.status,
      expiresAt: expiresAt ?? record.expiresAt,
      lastSentAt: lastSentAt ?? record.lastSentAt,
      sendAttempts: sendAttempts ?? record.sendAttempts,
      verificationAttempts: verificationAttempts ?? record.verificationAttempts,
    );
    challenges[record.id] = value;
    return value;
  }
}

class _DelayedProvider implements SmsVerificationProvider {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> startVerification({
    required String phoneE164,
    required String challengeId,
  }) async {}

  @override
  Future<SmsVerificationCheckResult> checkVerification({
    required String phoneE164,
    required String challengeId,
    required String code,
  }) async {
    started.complete();
    await release.future;
    return SmsVerificationCheckResult.approved;
  }
}

void main() {
  const rateSecret = 'test-only-rate-limit-secret-with-32-plus-characters';
  const ip = '127.0.0.1';

  test(
    'new number creates a stable phone identity and repeat login reuses it',
    () async {
      final repository = _MemorySmsRepository();
      final provider = MockVerifyProvider(mockSecret: rateSecret);
      final service = PassengerPhoneSmsAuthService(
        repository: repository,
        provider: provider,
        rateLimitSecret: rateSecret,
      );

      final challenge = await service.requestCode(
        phoneNumber: '+359888123456',
        ipAddress: ip,
      );
      expect(challenge.maskedPhone, '••••56');
      final first = await service.verifyCode(
        challengeId: challenge.challengeId,
        code: provider.codeForTesting('+359888123456', challenge.challengeId),
        ipAddress: ip,
      );
      expect(first.username, isNull);
      expect(first.passengerId, 'passenger-1');
      expect(
        () => service.verifyCode(
          challengeId: challenge.challengeId,
          code: provider.codeForTesting('+359888123456', challenge.challengeId),
          ipAddress: ip,
        ),
        throwsA(isA<PassengerPhoneSmsException>()),
      );

      final nextChallenge = await service.requestCode(
        phoneNumber: '00359 888 123 456',
        ipAddress: ip,
      );
      final returning = await service.verifyCode(
        challengeId: nextChallenge.challengeId,
        code: provider.codeForTesting(
          '+359888123456',
          nextChallenge.challengeId,
        ),
        ipAddress: ip,
      );
      expect(returning.passengerId, first.passengerId);
      expect(provider.startCount, 2);
    },
  );

  test('two phone numbers produce different identities', () async {
    final repository = _MemorySmsRepository();
    final provider = MockVerifyProvider(mockSecret: rateSecret);
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );
    final firstChallenge = await service.requestCode(
      phoneNumber: '+359888123456',
      ipAddress: ip,
    );
    final secondChallenge = await service.requestCode(
      phoneNumber: '+4915112345678',
      ipAddress: ip,
    );
    final first = await service.verifyCode(
      challengeId: firstChallenge.challengeId,
      code: provider.codeForTesting(
        '+359888123456',
        firstChallenge.challengeId,
      ),
      ipAddress: ip,
    );
    final second = await service.verifyCode(
      challengeId: secondChallenge.challengeId,
      code: provider.codeForTesting(
        '+4915112345678',
        secondChallenge.challengeId,
      ),
      ipAddress: ip,
    );
    expect(first.passengerId, isNot(second.passengerId));
  });

  test('resend honors cooldown and can retry after it elapses', () async {
    final repository = _MemorySmsRepository();
    final provider = MockVerifyProvider(mockSecret: rateSecret);
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );
    final challenge = await service.requestCode(
      phoneNumber: '+359888123456',
      ipAddress: ip,
    );
    expect(provider.startCount, 1);
    final immediate = await service.resendCode(
      challengeId: challenge.challengeId,
      ipAddress: ip,
    );
    expect(immediate.challengeId, challenge.challengeId);
    expect(provider.startCount, 1);

    repository.makeResendAvailable(challenge.challengeId);
    final resent = await service.resendCode(
      challengeId: challenge.challengeId,
      ipAddress: ip,
    );
    expect(resent.challengeId, challenge.challengeId);
    expect(provider.startCount, 2);
  });

  test('wrong code is rejected and approved code cannot be replayed', () async {
    final repository = _MemorySmsRepository();
    final provider = MockVerifyProvider(mockSecret: rateSecret);
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );
    final challenge = await service.requestCode(
      phoneNumber: '+359888123456',
      ipAddress: ip,
    );
    await expectLater(
      service.verifyCode(
        challengeId: challenge.challengeId,
        code: '111111',
        ipAddress: ip,
      ),
      throwsA(isA<PassengerPhoneSmsException>()),
    );
    final approved = await service.verifyCode(
      challengeId: challenge.challengeId,
      code: provider.codeForTesting('+359888123456', challenge.challengeId),
      ipAddress: ip,
    );
    expect(approved.passengerId, isNotEmpty);
    await expectLater(
      service.verifyCode(
        challengeId: challenge.challengeId,
        code: provider.codeForTesting('+359888123456', challenge.challengeId),
        ipAddress: ip,
      ),
      throwsA(isA<PassengerPhoneSmsException>()),
    );
  });

  test('concurrent verification permits only one provider check', () async {
    final repository = _MemorySmsRepository();
    final provider = _DelayedProvider();
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );
    final challenge = await service.requestCode(
      phoneNumber: '+359888123456',
      ipAddress: ip,
    );
    final first = service.verifyCode(
      challengeId: challenge.challengeId,
      code: '246810',
      ipAddress: ip,
    );
    await provider.started.future;
    await expectLater(
      service.verifyCode(
        challengeId: challenge.challengeId,
        code: '246810',
        ipAddress: ip,
      ),
      throwsA(isA<PassengerPhoneSmsException>()),
    );
    provider.release.complete();
    expect((await first).passengerId, isNotEmpty);
  });

  test('invalid phone is rejected before a provider operation', () async {
    final repository = _MemorySmsRepository();
    final provider = MockVerifyProvider(mockSecret: rateSecret);
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );
    await expectLater(
      service.requestCode(phoneNumber: '0888123456', ipAddress: ip),
      throwsA(isA<PassengerPhoneSmsException>()),
    );
    expect(repository.challenges, isEmpty);
  });

  test('administratively restricted number is never sent an SMS', () async {
    const phone = '+359888123456';
    final repository = _MemorySmsRepository()..restrictedPhones.add(phone);
    final provider = MockVerifyProvider(mockSecret: rateSecret);
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );

    final challenge = await service.requestCode(
      phoneNumber: phone,
      ipAddress: ip,
    );
    expect(challenge.maskedPhone, '••••56');
    expect(provider.startCount, 0);
    expect(repository.challenges.values.single.phoneE164, isNull);
    await expectLater(
      service.verifyCode(
        challengeId: challenge.challengeId,
        code: '123456',
        ipAddress: ip,
      ),
      throwsA(isA<PassengerPhoneSmsException>()),
    );
    expect(repository.passengerByPhone, isEmpty);
  });

  test('disabled profile cannot receive a phone session', () async {
    const phone = '+359888123456';
    final repository = _MemorySmsRepository();
    final provider = MockVerifyProvider(mockSecret: rateSecret);
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );
    final challenge = await service.requestCode(
      phoneNumber: phone,
      ipAddress: ip,
    );
    repository.disabledPhones.add(phone);

    await expectLater(
      service.verifyCode(
        challengeId: challenge.challengeId,
        code: provider.codeForTesting(phone, challenge.challengeId),
        ipAddress: ip,
      ),
      throwsA(isA<PassengerPhoneSmsException>()),
    );
    expect(repository.passengerByPhone, isEmpty);
  });

  test('disabled or unverified assigned phone is not sent an SMS', () async {
    const disabledPhone = '+359888123456';
    const assignedPhone = '+4915112345678';
    final repository = _MemorySmsRepository()
      ..disabledPhones.add(disabledPhone)
      ..unverifiedAssignedPhones.add(assignedPhone);
    final provider = MockVerifyProvider(mockSecret: rateSecret);
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );

    final disabled = await service.requestCode(
      phoneNumber: disabledPhone,
      ipAddress: ip,
    );
    final assigned = await service.requestCode(
      phoneNumber: assignedPhone,
      ipAddress: ip,
    );
    expect(disabled.challengeId, isNotEmpty);
    expect(assigned.challengeId, isNotEmpty);
    expect(provider.startCount, 0);
    expect(
      repository.challenges.values.map((challenge) => challenge.phoneE164),
      everyElement(isNull),
    );
  });

  test('expired challenge cannot be checked or replayed', () async {
    const phone = '+359888123456';
    final repository = _MemorySmsRepository();
    final provider = MockVerifyProvider(mockSecret: rateSecret);
    final service = PassengerPhoneSmsAuthService(
      repository: repository,
      provider: provider,
      rateLimitSecret: rateSecret,
    );
    final challenge = await service.requestCode(
      phoneNumber: phone,
      ipAddress: ip,
    );
    repository.expireChallenge(challenge.challengeId);

    await expectLater(
      service.verifyCode(
        challengeId: challenge.challengeId,
        code: provider.codeForTesting(phone, challenge.challengeId),
        ipAddress: ip,
      ),
      throwsA(isA<PassengerPhoneSmsException>()),
    );
    expect(repository.passengerByPhone, isEmpty);
  });

  test(
    'challenge left sending remains recoverable after provider recreation',
    () async {
      const phone = '+359888123456';
      final repository = _MemorySmsRepository();
      final firstProvider = MockVerifyProvider(mockSecret: rateSecret);
      final firstService = PassengerPhoneSmsAuthService(
        repository: repository,
        provider: firstProvider,
        rateLimitSecret: rateSecret,
      );
      final challenge = await firstService.requestCode(
        phoneNumber: phone,
        ipAddress: ip,
      );
      repository.setStatus(challenge.challengeId, SmsChallengeStatus.sending);

      final recoveredService = PassengerPhoneSmsAuthService(
        repository: repository,
        provider: MockVerifyProvider(mockSecret: rateSecret),
        rateLimitSecret: rateSecret,
      );
      final identity = await recoveredService.verifyCode(
        challengeId: challenge.challengeId,
        code: firstProvider.codeForTesting(phone, challenge.challengeId),
        ipAddress: ip,
      );

      expect(identity.passengerId, isNotEmpty);
      expect(
        repository.challenges[challenge.challengeId]?.status,
        SmsChallengeStatus.consumed,
      );
    },
  );

  test(
    'persistent rate limit is returned without creating a challenge',
    () async {
      final repository = _MemorySmsRepository()..forceRateLimited = true;
      final service = PassengerPhoneSmsAuthService(
        repository: repository,
        provider: MockVerifyProvider(mockSecret: rateSecret),
        rateLimitSecret: rateSecret,
      );

      await expectLater(
        service.requestCode(phoneNumber: '+359888123456', ipAddress: ip),
        throwsA(
          isA<PassengerPhoneSmsException>().having(
            (error) => error.error,
            'error',
            PassengerPhoneSmsError.rateLimited,
          ),
        ),
      );
      expect(repository.challenges, isEmpty);
    },
  );
}
