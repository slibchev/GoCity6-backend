enum PassengerSessionCreateResult { created, notFound, inactive, restricted }

enum PassengerRefreshResult {
  rotated,
  idempotentRetry,
  invalid,
  inactive,
  restricted,
  conflict,
  replayed,
}

enum PassengerActivityResult {
  recorded,
  duplicate,
  invalid,
  inactive,
  restricted,
}

class PassengerSessionPrincipal {
  const PassengerSessionPrincipal({
    required this.passengerId,
    required this.username,
    required this.authMethod,
    required this.sessionId,
  });

  final String passengerId;
  final String? username;
  final String authMethod;
  final String sessionId;
}

class PassengerSessionCreateOutcome {
  const PassengerSessionCreateOutcome(this.result, {this.principal});

  final PassengerSessionCreateResult result;
  final PassengerSessionPrincipal? principal;
}

class PassengerRefreshInspection {
  const PassengerRefreshInspection({
    required this.sessionId,
    required this.passengerId,
    required this.generation,
    required this.currentGeneration,
    required this.consumedAt,
    required this.consumedByRequestId,
    required this.revoked,
  });

  final String sessionId;
  final String passengerId;
  final int generation;
  final int currentGeneration;
  final DateTime? consumedAt;
  final String? consumedByRequestId;
  final bool revoked;
}

class PassengerRefreshOutcome {
  const PassengerRefreshOutcome(this.result, {this.principal});

  final PassengerRefreshResult result;
  final PassengerSessionPrincipal? principal;
}

abstract interface class PassengerSessionRepository {
  Future<PassengerSessionCreateOutcome> createSession({
    required String passengerId,
    required String sessionId,
    required String authMethod,
    required String refreshTokenDigest,
    required DateTime now,
  });

  Future<PassengerRefreshInspection?> inspectRefreshToken({
    required String refreshTokenDigest,
  });

  Future<PassengerRefreshOutcome> rotateRefreshToken({
    required String refreshTokenDigest,
    required String nextRefreshTokenDigest,
    required String refreshRequestId,
    required DateTime now,
  });

  Future<void> revokeRefreshToken({
    required String refreshTokenDigest,
    required DateTime now,
  });

  Future<bool> isSessionActive({
    required String passengerId,
    required String sessionId,
  });

  Future<PassengerActivityResult> recordActivity({
    required String passengerId,
    required String? sessionId,
    required String eventId,
    required String activityType,
    required DateTime now,
  });

  /// Deactivates the profile transactionally when its last meaningful activity
  /// is at least six calendar months old. Returns true only if still active.
  Future<bool> enforceInactivity({
    required String passengerId,
    required DateTime now,
  });

  Future<int> deactivateDuePassengers({
    required DateTime now,
    int batchSize = 100,
  });
}
