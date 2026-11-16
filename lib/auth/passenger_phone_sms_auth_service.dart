import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'passenger_phone_number_parser.dart';
import 'passenger_sms_auth_repository.dart';
import 'passenger_sms_verification_provider.dart';

enum PassengerPhoneSmsError {
  invalidPhone,
  rateLimited,
  providerUnavailable,
  challengeNotFound,
  invalidCode,
  verificationUnavailable,
}

class PassengerPhoneSmsException implements Exception {
  const PassengerPhoneSmsException(this.error);

  final PassengerPhoneSmsError error;
}

class PassengerSmsChallengeResponse {
  const PassengerSmsChallengeResponse({
    required this.challengeId,
    required this.maskedPhone,
    required this.expiresInSeconds,
    required this.resendAfterSeconds,
  });

  final String challengeId;
  final String maskedPhone;
  final int expiresInSeconds;
  final int resendAfterSeconds;

  Map<String, Object?> toJson() => {
    'challengeId': challengeId,
    'status': 'accepted',
    'maskedPhone': maskedPhone,
    'expiresInSeconds': expiresInSeconds,
    'resendAfterSeconds': resendAfterSeconds,
  };
}

class PassengerSmsAuthenticatedIdentity {
  const PassengerSmsAuthenticatedIdentity({
    required this.passengerId,
    required this.username,
  });

  final String passengerId;
  final String? username;
}

class PassengerPhoneSmsAuthService {
  PassengerPhoneSmsAuthService({
    required this.repository,
    required this.provider,
    required this.rateLimitSecret,
    PassengerPhoneNumberParser? phoneNumberParser,
    Uuid? uuid,
    DateTime Function()? clock,
  }) : _phoneNumberParser = phoneNumberParser ?? PassengerPhoneNumberParser(),
       _uuid = uuid ?? const Uuid(),
       _clock = clock ?? DateTime.now {
    if (rateLimitSecret.length < 32) {
      throw ArgumentError.value(
        rateLimitSecret.length,
        'rateLimitSecret',
        'Must contain at least 32 characters.',
      );
    }
  }

  final PassengerSmsAuthRepository repository;
  final SmsVerificationProvider provider;
  final String rateLimitSecret;
  final PassengerPhoneNumberParser _phoneNumberParser;
  final Uuid _uuid;
  final DateTime Function() _clock;

  Future<PassengerSmsChallengeResponse> requestCode({
    required String phoneNumber,
    required String ipAddress,
  }) async {
    late final ParsedPassengerPhoneNumber phone;
    try {
      phone = _phoneNumberParser.parse(phoneNumber);
    } on PassengerPhoneNumberException {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.invalidPhone,
      );
    }
    final phoneHash = _hash('phone:${phone.e164}');
    final ipHash = _hash(
      'ip:${ipAddress.trim().isEmpty ? 'unknown' : ipAddress}',
    );
    final prepared = await repository.prepareChallenge(
      challengeId: _uuid.v4(),
      phoneE164: phone.e164,
      regionCode: phone.regionCode,
      phoneHash: phoneHash,
      ipHash: ipHash,
    );
    if (prepared.result == SmsPrepareResult.rateLimited) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.rateLimited,
      );
    }
    final challenge = prepared.challenge;
    if (challenge == null) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.providerUnavailable,
      );
    }
    if (prepared.shouldSend) {
      try {
        await provider.startVerification(
          phoneE164: phone.e164,
          challengeId: challenge.id,
        );
        await repository.finishSend(
          challengeId: challenge.id,
          succeeded: true,
          resultUnknown: false,
          phoneHash: phoneHash,
          ipHash: ipHash,
        );
      } on SmsVerificationProviderException catch (error) {
        await repository.finishSend(
          challengeId: challenge.id,
          succeeded: false,
          resultUnknown: error.resultUnknown,
          phoneHash: phoneHash,
          ipHash: ipHash,
        );
        throw const PassengerPhoneSmsException(
          PassengerPhoneSmsError.providerUnavailable,
        );
      } catch (_) {
        await repository.finishSend(
          challengeId: challenge.id,
          succeeded: false,
          resultUnknown: true,
          phoneHash: phoneHash,
          ipHash: ipHash,
        );
        throw const PassengerPhoneSmsException(
          PassengerPhoneSmsError.providerUnavailable,
        );
      }
    }
    return _response(challenge, phone.e164);
  }

  Future<PassengerSmsChallengeResponse> resendCode({
    required String challengeId,
    required String ipAddress,
  }) async {
    if (!_isUuid(challengeId)) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.challengeNotFound,
      );
    }
    final ipHash = _hash(
      'ip:${ipAddress.trim().isEmpty ? 'unknown' : ipAddress}',
    );
    // The phone hash is filled by the repository result so no raw number has
    // to cross the route/controller boundary or be put in logs.
    final preparation = await repository.prepareResend(
      challengeId: challengeId,
      phoneHash: _hash('resend:$challengeId'),
      ipHash: ipHash,
    );
    if (preparation.result == SmsPrepareResult.rateLimited) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.rateLimited,
      );
    }
    if (preparation.result == SmsPrepareResult.cooldown) {
      final record = preparation.challenge;
      final recordPhone = record?.phoneE164;
      if (record == null || recordPhone == null) {
        throw const PassengerPhoneSmsException(
          PassengerPhoneSmsError.challengeNotFound,
        );
      }
      return _response(record, recordPhone);
    }
    final challenge = preparation.challenge;
    final challengePhone = challenge?.phoneE164;
    if (challenge == null ||
        challengePhone == null ||
        preparation.result != SmsPrepareResult.prepared) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.challengeNotFound,
      );
    }
    final phoneHash = _hash('phone:$challengePhone');
    try {
      await provider.startVerification(
        phoneE164: challengePhone,
        challengeId: challenge.id,
      );
      await repository.finishSend(
        challengeId: challenge.id,
        succeeded: true,
        resultUnknown: false,
        phoneHash: phoneHash,
        ipHash: ipHash,
      );
    } on SmsVerificationProviderException catch (error) {
      await repository.finishSend(
        challengeId: challenge.id,
        succeeded: false,
        resultUnknown: error.resultUnknown,
        phoneHash: phoneHash,
        ipHash: ipHash,
      );
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.providerUnavailable,
      );
    } catch (_) {
      await repository.finishSend(
        challengeId: challenge.id,
        succeeded: false,
        resultUnknown: true,
        phoneHash: phoneHash,
        ipHash: ipHash,
      );
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.providerUnavailable,
      );
    }
    return _response(challenge, challengePhone);
  }

  Future<PassengerSmsAuthenticatedIdentity> verifyCode({
    required String challengeId,
    required String code,
    required String ipAddress,
  }) async {
    if (!_isUuid(challengeId)) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.challengeNotFound,
      );
    }
    final normalizedCode = code.trim();
    if (!RegExp(r'^[0-9]{4,10}$').hasMatch(normalizedCode)) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.invalidCode,
      );
    }
    final ipHash = _hash(
      'ip:${ipAddress.trim().isEmpty ? 'unknown' : ipAddress}',
    );
    // beginVerification consumes persistent per-IP and per-challenge limits.
    final reservation = await repository.beginVerification(
      challengeId: challengeId,
      phoneHash: _hash('challenge:$challengeId'),
      ipHash: ipHash,
    );
    if (reservation.result == SmsVerificationReservationResult.rateLimited) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.rateLimited,
      );
    }
    final challenge = reservation.challenge;
    final challengePhone = challenge?.phoneE164;
    if (reservation.result != SmsVerificationReservationResult.reserved ||
        challenge == null ||
        challengePhone == null) {
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.challengeNotFound,
      );
    }
    final phoneHash = _hash('phone:$challengePhone');
    late final SmsVerificationCheckResult check;
    try {
      check = await provider.checkVerification(
        phoneE164: challengePhone,
        challengeId: challenge.id,
        code: normalizedCode,
      );
    } on SmsVerificationProviderException {
      await repository.markCheckUnknown(
        challengeId: challenge.id,
        phoneHash: phoneHash,
        ipHash: ipHash,
      );
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.verificationUnavailable,
      );
    } catch (_) {
      await repository.markCheckUnknown(
        challengeId: challenge.id,
        phoneHash: phoneHash,
        ipHash: ipHash,
      );
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.verificationUnavailable,
      );
    }
    if (check != SmsVerificationCheckResult.approved) {
      await repository.rejectVerification(
        challengeId: challenge.id,
        expired: check == SmsVerificationCheckResult.notFound,
        phoneHash: phoneHash,
        ipHash: ipHash,
      );
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.invalidCode,
      );
    }

    try {
      final completion = await repository.approveVerification(
        challengeId: challenge.id,
        phoneHash: phoneHash,
        ipHash: ipHash,
      );
      if (completion.result != SmsVerificationCompletion.authenticated ||
          completion.passengerId == null) {
        throw const PassengerPhoneSmsException(
          PassengerPhoneSmsError.invalidCode,
        );
      }
      return PassengerSmsAuthenticatedIdentity(
        passengerId: completion.passengerId!,
        username: completion.username,
      );
    } on PassengerPhoneSmsException {
      rethrow;
    } catch (_) {
      // Twilio has one-use verification checks. If approval succeeded upstream
      // but PostgreSQL could not commit, do not issue a token; make the challenge
      // unusable and require a fresh challenge instead of false authentication.
      await repository.markCheckUnknown(
        challengeId: challenge.id,
        phoneHash: phoneHash,
        ipHash: ipHash,
      );
      throw const PassengerPhoneSmsException(
        PassengerPhoneSmsError.verificationUnavailable,
      );
    }
  }

  PassengerSmsChallengeResponse _response(
    SmsChallengeRecord challenge,
    String phone,
  ) {
    final remaining = challenge.expiresAt
        .difference(_clock().toUtc())
        .inSeconds;
    final sentAt = challenge.lastSentAt;
    final resendRemaining = sentAt == null
        ? 0
        : 60 - _clock().toUtc().difference(sentAt).inSeconds;
    return PassengerSmsChallengeResponse(
      challengeId: challenge.id,
      maskedPhone: _maskPhone(phone),
      expiresInSeconds: remaining.clamp(0, 600),
      resendAfterSeconds: resendRemaining.clamp(0, 60),
    );
  }

  String _maskPhone(String phone) {
    final suffix = phone.length > 2 ? phone.substring(phone.length - 2) : phone;
    return '••••$suffix';
  }

  String _hash(String value) => Hmac(
    sha256,
    utf8.encode(rateLimitSecret),
  ).convert(utf8.encode(value)).toString();

  bool _isUuid(String value) => RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  ).hasMatch(value);
}
