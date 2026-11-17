import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'passenger_authentication_service.dart';
import 'passenger_session_repository.dart';
import 'passenger_token_service.dart';

class PassengerSessionTokens {
  const PassengerSessionTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.passengerId,
    required this.username,
    required this.authMethod,
    required this.sessionId,
    required this.expiresInSeconds,
  });

  final String accessToken;
  final String refreshToken;
  final String passengerId;
  final String? username;
  final String authMethod;
  final String sessionId;
  final int expiresInSeconds;

  Map<String, Object?> toJson() => {
    'token': accessToken,
    'tokenType': 'Bearer',
    'expiresInSeconds': expiresInSeconds,
    'refreshToken': refreshToken,
    'passenger': {
      'id': passengerId,
      'username': username,
      if (authMethod == 'phone') 'authMethod': 'phone',
    },
  };
}

enum PassengerSessionFailure { inactive, restricted, unavailable }

class PassengerSessionException implements Exception {
  const PassengerSessionException(this.failure);
  final PassengerSessionFailure failure;
}

class PassengerSessionService implements PassengerSessionChecker {
  PassengerSessionService({
    required this.repository,
    required this.tokenService,
    required String refreshSecret,
    DateTime Function()? clock,
    Random? random,
    Uuid? uuid,
  }) : _refreshKey = utf8.encode(refreshSecret),
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure(),
       _uuid = uuid ?? const Uuid() {
    if (refreshSecret.length < 32) {
      throw ArgumentError.value(
        refreshSecret.length,
        'refreshSecret',
        'Must contain at least 32 characters.',
      );
    }
  }

  final PassengerSessionRepository repository;
  final PassengerTokenService tokenService;
  final List<int> _refreshKey;
  final DateTime Function() _clock;
  final Random _random;
  final Uuid _uuid;

  Future<PassengerSessionTokens> createSession({
    required AuthenticatedPassenger passenger,
  }) async {
    final sessionId = _uuid.v4();
    final refreshToken = _newRandomToken();
    final result = await repository.createSession(
      passengerId: passenger.id,
      sessionId: sessionId,
      authMethod: passenger.authMethod,
      refreshTokenDigest: _digest(refreshToken),
      now: _clock().toUtc(),
    );
    final principal = result.principal;
    if (result.result != PassengerSessionCreateResult.created ||
        principal == null) {
      throw PassengerSessionException(switch (result.result) {
        PassengerSessionCreateResult.inactive =>
          PassengerSessionFailure.inactive,
        PassengerSessionCreateResult.restricted =>
          PassengerSessionFailure.restricted,
        _ => PassengerSessionFailure.unavailable,
      });
    }
    return _tokens(principal, refreshToken);
  }

  Future<PassengerSessionTokens?> refresh({
    required String refreshToken,
    required String refreshRequestId,
  }) async {
    if (!_isUuid(refreshRequestId) ||
        refreshToken.length < 40 ||
        refreshToken.length > 128 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(refreshToken)) {
      return null;
    }
    final inspection = await repository.inspectRefreshToken(
      refreshTokenDigest: _digest(refreshToken),
    );
    if (inspection == null || inspection.revoked) return null;
    final nextToken = _rotatedToken(
      sessionId: inspection.sessionId,
      generation: inspection.generation + 1,
      requestId: refreshRequestId.toLowerCase(),
      previousToken: refreshToken,
    );
    final result = await repository.rotateRefreshToken(
      refreshTokenDigest: _digest(refreshToken),
      nextRefreshTokenDigest: _digest(nextToken),
      refreshRequestId: refreshRequestId.toLowerCase(),
      now: _clock().toUtc(),
    );
    final principal = result.principal;
    if ((result.result != PassengerRefreshResult.rotated &&
            result.result != PassengerRefreshResult.idempotentRetry) ||
        principal == null) {
      return null;
    }
    return _tokens(principal, nextToken);
  }

  Future<void> logout({required String refreshToken}) async {
    if (refreshToken.length < 40 ||
        refreshToken.length > 128 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(refreshToken)) {
      return;
    }
    await repository.revokeRefreshToken(
      refreshTokenDigest: _digest(refreshToken),
      now: _clock().toUtc(),
    );
  }

  Future<PassengerActivityResult> recordActivity({
    required String passengerId,
    required String? sessionId,
    required String eventId,
    required String activityType,
  }) {
    if (!_isUuid(eventId) ||
        (activityType != 'foreground' && activityType != 'interaction')) {
      return Future.value(PassengerActivityResult.invalid);
    }
    return repository.recordActivity(
      passengerId: passengerId,
      sessionId: sessionId,
      eventId: eventId.toLowerCase(),
      activityType: activityType,
      now: _clock().toUtc(),
    );
  }

  Future<bool> ensurePassengerActive(String passengerId) => repository
      .enforceInactivity(passengerId: passengerId, now: _clock().toUtc());

  @override
  Future<bool> isPassengerSessionActive({
    required String passengerId,
    required String sessionId,
  }) => repository.isSessionActive(
    passengerId: passengerId,
    sessionId: sessionId,
  );

  PassengerSessionTokens _tokens(
    PassengerSessionPrincipal principal,
    String refreshToken,
  ) => PassengerSessionTokens(
    accessToken: tokenService.createToken(
      passengerId: principal.passengerId,
      username: principal.username,
      authMethod: principal.authMethod,
      sessionId: principal.sessionId,
    ),
    refreshToken: refreshToken,
    passengerId: principal.passengerId,
    username: principal.username,
    authMethod: principal.authMethod,
    sessionId: principal.sessionId,
    expiresInSeconds: tokenService.tokenLifetime.inSeconds,
  );

  String _newRandomToken() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  String _rotatedToken({
    required String sessionId,
    required int generation,
    required String requestId,
    required String previousToken,
  }) {
    final input = utf8.encode(
      'city6/passenger-refresh-rotation/v1|$sessionId|$generation|'
      '$requestId|$previousToken',
    );
    return base64UrlEncode(Hmac(sha256, _refreshKey).convert(input).bytes)
        .replaceAll('=', '');
  }

  String _digest(String token) => Hmac(
    sha256,
    _refreshKey,
  ).convert(utf8.encode('city6/passenger-refresh-digest/v1|$token')).toString();

  bool _isUuid(String value) => RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  ).hasMatch(value);
}
