import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'admin_auth_models.dart';
import 'admin_auth_repository.dart';
import 'argon2_admin_password_hasher.dart';

enum AdminLogoutResult { revoked, alreadyInactive, invalidCsrf }

final class AdminAuthenticationService {
  AdminAuthenticationService._({
    required this.repository,
    required this.passwordHasher,
    required List<int> csrfSecret,
    required this.dummyPasswordHash,
    Random? random,
    Uuid? uuid,
    DateTime Function()? clock,
  }) : _csrfSecret = List<int>.unmodifiable(csrfSecret),
       _random = random ?? Random.secure(),
       _uuid = uuid ?? const Uuid(),
       _clock = clock ?? DateTime.now;

  static Future<AdminAuthenticationService> create({
    required AdminAuthRepository repository,
    required AdminPasswordHasher passwordHasher,
    required String csrfSecret,
    Random? random,
    Uuid? uuid,
    DateTime Function()? clock,
  }) async {
    final secretBytes = utf8.encode(csrfSecret);
    if (secretBytes.length < 32) {
      throw ArgumentError.value(
        secretBytes.length,
        'csrfSecret',
        'Must contain at least 32 UTF-8 bytes.',
      );
    }

    final secureRandom = random ?? Random.secure();
    final dummyBytes = List<int>.generate(
      32,
      (_) => secureRandom.nextInt(256),
      growable: false,
    );
    final dummyPassword = base64UrlEncode(dummyBytes);
    final dummyHash = await passwordHasher.hash(dummyPassword);

    return AdminAuthenticationService._(
      repository: repository,
      passwordHasher: passwordHasher,
      csrfSecret: secretBytes,
      dummyPasswordHash: dummyHash,
      random: secureRandom,
      uuid: uuid,
      clock: clock,
    );
  }

  final AdminAuthRepository repository;
  final AdminPasswordHasher passwordHasher;
  final List<int> _csrfSecret;
  final String dummyPasswordHash;
  final Random _random;
  final Uuid _uuid;
  final DateTime Function() _clock;

  Future<AdminAuthenticatedSession?> login({
    required String username,
    required String password,
  }) async {
    final normalizedUsername = normalizeAdminUsername(username);
    final account = normalizedUsername.isEmpty
        ? null
        : await repository.findAccountByNormalizedUsername(normalizedUsername);
    final candidateHash = account?.passwordHash ?? dummyPasswordHash;

    bool passwordMatches;
    try {
      passwordMatches = await passwordHasher.verify(password, candidateHash);
    } catch (_) {
      passwordMatches = false;
    }
    if (account == null || !passwordMatches) {
      await repository.recordLoginFailure(occurredAt: _clock().toUtc());
      return null;
    }

    final sessionToken = _newSessionToken();
    final sessionId = _uuid.v4();
    final now = _clock().toUtc();
    final sessionCreated = await repository.createSession(
      sessionId: sessionId,
      adminId: account.id,
      tokenDigest: digestSessionToken(sessionToken),
      expectedPasswordHash: account.passwordHash,
      createdAt: now,
    );
    if (!sessionCreated) return null;
    final principal = AdminSessionPrincipal(
      adminId: account.id,
      username: account.username,
      sessionId: sessionId,
    );
    return AdminAuthenticatedSession(
      principal: principal,
      sessionToken: sessionToken,
      csrfToken: csrfTokenFor(sessionToken),
    );
  }

  Future<AdminSessionPrincipal?> restoreSession(String? sessionToken) async {
    if (!_isSessionToken(sessionToken)) return null;
    return repository.findActiveSessionByTokenDigest(
      digestSessionToken(sessionToken!),
    );
  }

  Future<AdminLogoutResult> logout({
    required String sessionToken,
    required String csrfToken,
  }) async {
    if (!_isSessionToken(sessionToken) ||
        !csrfTokenMatches(sessionToken, csrfToken)) {
      return AdminLogoutResult.invalidCsrf;
    }
    final result = await repository.revokeSessionByTokenDigest(
      tokenDigest: digestSessionToken(sessionToken),
      revokedAt: _clock().toUtc(),
    );
    return switch (result) {
      AdminSessionRevocationResult.revoked => AdminLogoutResult.revoked,
      AdminSessionRevocationResult.notFound =>
        AdminLogoutResult.alreadyInactive,
    };
  }

  String csrfTokenFor(String sessionToken) {
    final tokenBytes = _decodeSessionToken(sessionToken);
    final payload = <int>[
      ...utf8.encode('city6/admin/csrf/v1|'),
      ...tokenBytes,
    ];
    return base64UrlEncode(Hmac(sha256, _csrfSecret).convert(payload).bytes)
        .replaceAll('=', '');
  }

  bool csrfTokenMatches(String sessionToken, String candidate) {
    final expected = utf8.encode(csrfTokenFor(sessionToken));
    final actual = utf8.encode(candidate);
    if (expected.length != actual.length) return false;
    var difference = 0;
    for (var index = 0; index < expected.length; index++) {
      difference |= expected[index] ^ actual[index];
    }
    return difference == 0;
  }

  String digestSessionToken(String token) =>
      sha256.convert(_decodeSessionToken(token)).toString();

  DateTime nowUtc() => _clock().toUtc();

  String _newSessionToken() {
    final bytes = List<int>.generate(
      32,
      (_) => _random.nextInt(256),
      growable: false,
    );
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  bool _isSessionToken(String? value) {
    if (value == null ||
        value.length != 43 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value)) {
      return false;
    }
    try {
      return _decodeSessionToken(value).length == 32;
    } on FormatException {
      return false;
    }
  }

  List<int> _decodeSessionToken(String value) =>
      base64Url.decode(base64Url.normalize(value));
}

String normalizeAdminUsername(String value) => value.trim().toLowerCase();
