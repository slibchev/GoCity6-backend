import 'admin_auth_models.dart';

abstract interface class AdminAuthRepository {
  Future<AdminAccount?> findAccountByNormalizedUsername(String username);

  Future<AdminSessionPrincipal?> findActiveSessionByTokenDigest(
    String tokenDigest,
  );

  Future<bool> createSession({
    required String sessionId,
    required int adminId,
    required String tokenDigest,
    required String expectedPasswordHash,
    required DateTime createdAt,
  });

  Future<void> recordLoginFailure({required DateTime occurredAt});

  /// Returns false if the singleton account already exists or its username
  /// conflicts with the normalized unique key.
  Future<bool> createInitialAdmin({
    required String username,
    required String usernameNormalized,
    required String passwordHash,
    required DateTime createdAt,
  });

  /// Updates the password and revokes every active session atomically.
  Future<bool> recoverAdminPassword({
    required String passwordHash,
    required DateTime recoveredAt,
  });

  Future<AdminSessionRevocationResult> revokeSessionByTokenDigest({
    required String tokenDigest,
    required DateTime revokedAt,
  });

  Future<bool> revokeSessionById({
    required String sessionId,
    required DateTime revokedAt,
    required String reason,
  });
}
