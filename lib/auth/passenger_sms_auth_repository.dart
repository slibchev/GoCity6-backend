enum SmsChallengeStatus {
  sending,
  pending,
  checking,
  sendUnknown,
  checkUnknown,
  consumed,
  expired,
  locked,
  suppressed,
  providerFailed,
}

class SmsChallengeRecord {
  const SmsChallengeRecord({
    required this.id,
    required this.phoneE164,
    required this.regionCode,
    required this.status,
    required this.expiresAt,
    required this.lastSentAt,
    required this.sendAttempts,
    required this.verificationAttempts,
  });

  final String id;
  final String? phoneE164;
  final String regionCode;
  final SmsChallengeStatus status;
  final DateTime expiresAt;
  final DateTime? lastSentAt;
  final int sendAttempts;
  final int verificationAttempts;
}

enum SmsPrepareResult { prepared, existing, rateLimited, notFound, cooldown }

class SmsChallengePreparation {
  const SmsChallengePreparation({
    required this.result,
    this.challenge,
    this.shouldSend = false,
  });

  final SmsPrepareResult result;
  final SmsChallengeRecord? challenge;
  final bool shouldSend;
}

enum SmsVerificationReservationResult {
  reserved,
  notFound,
  expired,
  locked,
  alreadyUsed,
  rateLimited,
}

class SmsVerificationReservation {
  const SmsVerificationReservation({required this.result, this.challenge});

  final SmsVerificationReservationResult result;
  final SmsChallengeRecord? challenge;
}

enum SmsVerificationCompletion { authenticated, invalid, restricted, conflict }

class SmsVerificationCompletionResult {
  const SmsVerificationCompletionResult(
    this.result, {
    this.passengerId,
    this.username,
  });

  final SmsVerificationCompletion result;
  final String? passengerId;
  final String? username;
}

abstract interface class PassengerSmsAuthRepository {
  Future<SmsChallengePreparation> prepareChallenge({
    required String challengeId,
    required String phoneE164,
    required String regionCode,
    required String phoneHash,
    required String? ipHash,
  });

  Future<SmsChallengePreparation> prepareResend({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  });

  Future<void> finishSend({
    required String challengeId,
    required bool succeeded,
    required bool resultUnknown,
    required String phoneHash,
    required String? ipHash,
  });

  Future<SmsVerificationReservation> beginVerification({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  });

  Future<void> rejectVerification({
    required String challengeId,
    required bool expired,
    required String phoneHash,
    required String? ipHash,
  });

  Future<void> markCheckUnknown({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  });

  Future<SmsVerificationCompletionResult> approveVerification({
    required String challengeId,
    required String phoneHash,
    required String? ipHash,
  });
}
