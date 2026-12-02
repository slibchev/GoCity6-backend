import 'admin_auth_models.dart';
import 'admin_auth_repository.dart';
import 'admin_authentication_service.dart';
import 'argon2_admin_password_hasher.dart';

final class AdminProvisioningService {
  const AdminProvisioningService({
    required this.repository,
    required this.passwordHasher,
    this.clock,
  });

  final AdminAuthRepository repository;
  final AdminPasswordHasher passwordHasher;
  final DateTime Function()? clock;

  DateTime get _now => (clock ?? DateTime.now)().toUtc();

  Future<bool> bootstrap({
    required String username,
    required String password,
    required String passwordConfirmation,
  }) async {
    final normalizedUsername = normalizeAdminUsername(username);
    if (normalizedUsername.isEmpty) {
      throw const AdminCredentialValidationException('invalid_username');
    }
    _validatePassword(password);
    if (password != passwordConfirmation) {
      throw const AdminCredentialValidationException(
        'password_confirmation_mismatch',
      );
    }
    final hash = await passwordHasher.hash(password);
    return repository.createInitialAdmin(
      username: username.trim(),
      usernameNormalized: normalizedUsername,
      passwordHash: hash,
      createdAt: _now,
    );
  }

  Future<bool> recoverPassword({
    required String password,
    required String passwordConfirmation,
  }) async {
    _validatePassword(password);
    if (password != passwordConfirmation) {
      throw const AdminCredentialValidationException(
        'password_confirmation_mismatch',
      );
    }
    final hash = await passwordHasher.hash(password);
    return repository.recoverAdminPassword(
      passwordHash: hash,
      recoveredAt: _now,
    );
  }

  Future<bool> revokeCompromisedSession({
    required String sessionId,
    required String reason,
  }) async {
    if (!_isUuid(sessionId) || reason.trim().isEmpty) {
      throw const AdminCredentialValidationException('invalid_revoke_request');
    }
    return repository.revokeSessionById(
      sessionId: sessionId.toLowerCase(),
      revokedAt: _now,
      reason: reason.trim(),
    );
  }

  void _validatePassword(String password) {
    if (password.runes.length < 6) {
      throw const AdminCredentialValidationException('password_too_short');
    }
  }

  bool _isUuid(String value) => RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  ).hasMatch(value);
}
