class AdminAccount {
  const AdminAccount({
    required this.id,
    required this.username,
    required this.usernameNormalized,
    required this.passwordHash,
  });

  final int id;
  final String username;
  final String usernameNormalized;
  final String passwordHash;
}

class AdminSessionPrincipal {
  const AdminSessionPrincipal({
    required this.adminId,
    required this.username,
    required this.sessionId,
  });

  final int adminId;
  final String username;
  final String sessionId;
}

class AdminAuthenticatedSession {
  const AdminAuthenticatedSession({
    required this.principal,
    required this.sessionToken,
    required this.csrfToken,
  });

  final AdminSessionPrincipal principal;
  final String sessionToken;
  final String csrfToken;
}

enum AdminSessionRevocationResult { revoked, notFound }

class AdminCredentialValidationException implements Exception {
  const AdminCredentialValidationException(this.code);

  final String code;
}
