import 'package:gocity6_backend/auth/passenger_authentication_service.dart';
import 'package:gocity6_backend/auth/passenger_session_repository.dart';
import 'package:gocity6_backend/auth/passenger_session_service.dart';
import 'package:gocity6_backend/auth/passenger_token_service.dart';
import 'package:gocity6_backend/auth/postgres_passenger_session_repository.dart';
import 'package:test/test.dart';

const passengerId = 'unit-passenger';
const username = 'unit-passenger-user';

void main() {
  const secret = 'unit-test-only-passenger-refresh-secret-32';
  final now = DateTime.utc(2026, 11, 17, 12);
  late _MemorySessions repository;
  late PassengerSessionService service;

  setUp(() {
    repository = _MemorySessions();
    service = PassengerSessionService(
      repository: repository,
      tokenService: PassengerTokenService(secret: 'unit-jwt-secret'),
      refreshSecret: secret,
      clock: () => now,
    );
  });

  test(
    'refresh retry after a lost response returns the same successor',
    () async {
      final issued = await _create(service);
      final requestId = 'c6c24699-8ae4-4ca9-a877-22497e2d68ac';

      final first = await service.refresh(
        refreshToken: issued.refreshToken,
        refreshRequestId: requestId,
      );
      final retry = await service.refresh(
        refreshToken: issued.refreshToken,
        refreshRequestId: requestId,
      );

      expect(first, isNotNull);
      expect(retry?.refreshToken, first?.refreshToken);
      expect(retry?.passengerId, passengerId);
      expect(repository.meaningfulActivityCount, 1);
      expect(repository.tokens.keys.every((key) => key.length == 64), isTrue);
    },
  );

  test('concurrent same-request refresh is idempotent', () async {
    final issued = await _create(service);
    const requestId = '622f3153-2929-4d8d-8f8c-36516ff5c781';

    final results = await Future.wait([
      service.refresh(
        refreshToken: issued.refreshToken,
        refreshRequestId: requestId,
      ),
      service.refresh(
        refreshToken: issued.refreshToken,
        refreshRequestId: requestId,
      ),
    ]);

    expect(results[0]?.refreshToken, isNotNull);
    expect(results[1]?.refreshToken, results[0]?.refreshToken);
    expect(repository.generationCount, 2);
  });

  test('different request ID cannot replay a consumed current token', () async {
    final issued = await _create(service);
    final first = await service.refresh(
      refreshToken: issued.refreshToken,
      refreshRequestId: '6f5c7a52-d930-4af1-a5b9-520be19abc2a',
    );

    final conflicting = await service.refresh(
      refreshToken: issued.refreshToken,
      refreshRequestId: 'e80e08c6-b780-4ee1-99f0-e8c769402d23',
    );

    expect(first, isNotNull);
    expect(conflicting, isNull);
    expect(repository.revoked, isFalse);
  });

  test(
    'a refresh request ID cannot be reused for a later generation',
    () async {
      final issued = await _create(service);
      const requestId = 'e99493fd-9c59-4e46-8d2e-294d685528bb';
      final first = await service.refresh(
        refreshToken: issued.refreshToken,
        refreshRequestId: requestId,
      );
      final secondGeneration = await service.refresh(
        refreshToken: first!.refreshToken,
        refreshRequestId: requestId,
      );

      expect(secondGeneration, isNull);
      expect(repository.generation, 1);
    },
  );

  test('old refresh generation replay revokes the session', () async {
    final issued = await _create(service);
    final first = await service.refresh(
      refreshToken: issued.refreshToken,
      refreshRequestId: 'e1d22a80-8b09-44a1-9583-01c04bd6bf1e',
    );
    final second = await service.refresh(
      refreshToken: first!.refreshToken,
      refreshRequestId: 'e7398938-8660-4bed-a35c-88477c0d2df5',
    );
    expect(second, isNotNull);

    final replay = await service.refresh(
      refreshToken: issued.refreshToken,
      refreshRequestId: 'e1d22a80-8b09-44a1-9583-01c04bd6bf1e',
    );

    expect(replay, isNull);
    expect(repository.revoked, isTrue);
  });

  test(
    'logout revokes the refresh session and duplicate logout is safe',
    () async {
      final issued = await _create(service);
      await service.logout(refreshToken: issued.refreshToken);
      await service.logout(refreshToken: issued.refreshToken);

      expect(repository.revoked, isTrue);
      expect(
        await service.refresh(
          refreshToken: issued.refreshToken,
          refreshRequestId: 'fc7c5b3f-5fa0-498c-9ae2-90bbaca2acb4',
        ),
        isNull,
      );
    },
  );

  test('background refresh does not record meaningful activity', () async {
    final issued = await _create(service);
    await service.refresh(
      refreshToken: issued.refreshToken,
      refreshRequestId: '2a74d17a-6203-4fea-a670-0954d525ac63',
    );
    expect(repository.meaningfulActivityCount, 1);
  });

  test(
    'activity event is idempotent and unknown event IDs are invalid',
    () async {
      final issued = await _create(service);
      final first = await service.recordActivity(
        passengerId: issued.passengerId,
        sessionId: issued.sessionId,
        eventId: '81ed0180-358b-402b-9c1f-8d25ce377ba2',
        activityType: 'interaction',
      );
      final duplicate = await service.recordActivity(
        passengerId: issued.passengerId,
        sessionId: issued.sessionId,
        eventId: '81ed0180-358b-402b-9c1f-8d25ce377ba2',
        activityType: 'interaction',
      );

      expect(first, PassengerActivityResult.recorded);
      expect(duplicate, PassengerActivityResult.duplicate);
      expect(repository.meaningfulActivityCount, 2);
      expect(
        await service.recordActivity(
          passengerId: issued.passengerId,
          sessionId: issued.sessionId,
          eventId: 'bad-id',
          activityType: 'interaction',
        ),
        PassengerActivityResult.invalid,
      );
    },
  );

  test('access JWT binds to the refresh session', () async {
    final issued = await _create(service);
    final payload = service.tokenService.verifyToken(issued.accessToken);
    expect(payload?.passengerId, passengerId);
    expect(payload?.sessionId, issued.sessionId);
    expect(payload?.authMethod, 'phone');
  });

  test('six calendar months preserve UTC boundaries for dates 16, 28, 29, 30 and 31', () {
    expect(
      databaseCalendarMonthsAfter(DateTime.utc(2026, 5, 16, 12), 6),
      DateTime.utc(2026, 11, 16, 12),
    );
    expect(
      DateTime.utc(
        2026,
        11,
        17,
        12,
      ).isAfter(databaseCalendarMonthsAfter(DateTime.utc(2026, 5, 16, 12), 6)),
      isTrue,
    );
    expect(
      databaseCalendarMonthsAfter(DateTime.utc(2026, 8, 28, 9), 6),
      DateTime.utc(2027, 2, 28, 9),
    );
    expect(
      databaseCalendarMonthsAfter(DateTime.utc(2024, 2, 29), 6),
      DateTime.utc(2024, 8, 29),
    );
    expect(
      databaseCalendarMonthsAfter(DateTime.utc(2026, 8, 30), 6),
      DateTime.utc(2027, 2, 28),
    );
    expect(
      databaseCalendarMonthsAfter(DateTime.utc(2026, 8, 31), 6),
      DateTime.utc(2027, 2, 28),
    );
    expect(
      databaseCalendarMonthsAfter(DateTime.utc(2024, 8, 31, 9, 10), 6),
      DateTime.utc(2025, 2, 28, 9, 10),
    );
    expect(
      databaseCalendarMonthsAfter(DateTime.utc(2024, 2, 29), 6),
      DateTime.utc(2024, 8, 29),
    );
  });
}

Future<PassengerSessionTokens> _create(PassengerSessionService service) =>
    service.createSession(
      passenger: const AuthenticatedPassenger(
        id: passengerId,
        username: username,
        authMethod: 'phone',
      ),
    );

class _MemorySessions implements PassengerSessionRepository {
  final Map<String, _TokenRecord> tokens = {};
  String? currentDigest;
  String? sessionId;
  int generation = 0;
  bool revoked = false;
  int meaningfulActivityCount = 0;
  final Set<String> usedRequestIds = {};

  int get generationCount => tokens.length;

  @override
  Future<PassengerSessionCreateOutcome> createSession({
    required String passengerId,
    required String sessionId,
    required String authMethod,
    required String refreshTokenDigest,
    required DateTime now,
  }) async {
    this.sessionId = sessionId;
    currentDigest = refreshTokenDigest;
    tokens[refreshTokenDigest] = _TokenRecord(0);
    meaningfulActivityCount++;
    return PassengerSessionCreateOutcome(
      PassengerSessionCreateResult.created,
      principal: PassengerSessionPrincipal(
        passengerId: passengerId,
        username: username,
        authMethod: authMethod,
        sessionId: sessionId,
      ),
    );
  }

  @override
  Future<PassengerRefreshInspection?> inspectRefreshToken({
    required String refreshTokenDigest,
  }) async {
    final record = tokens[refreshTokenDigest];
    if (record == null || sessionId == null) return null;
    return PassengerRefreshInspection(
      sessionId: sessionId!,
      passengerId: passengerId,
      generation: record.generation,
      currentGeneration: generation,
      consumedAt: record.requestId == null ? null : DateTime.utc(2026),
      consumedByRequestId: record.requestId,
      revoked: revoked,
    );
  }

  @override
  Future<PassengerRefreshOutcome> rotateRefreshToken({
    required String refreshTokenDigest,
    required String nextRefreshTokenDigest,
    required String refreshRequestId,
    required DateTime now,
  }) async {
    final record = tokens[refreshTokenDigest];
    if (record == null || revoked) {
      return const PassengerRefreshOutcome(PassengerRefreshResult.invalid);
    }
    if (record.requestId == null && record.generation == generation) {
      if (usedRequestIds.contains(refreshRequestId)) {
        return _outcome(PassengerRefreshResult.conflict);
      }
      record.requestId = refreshRequestId;
      usedRequestIds.add(refreshRequestId);
      tokens[nextRefreshTokenDigest] = _TokenRecord(generation + 1);
      currentDigest = nextRefreshTokenDigest;
      generation++;
      return _outcome(PassengerRefreshResult.rotated);
    }
    if (record.generation == generation - 1 && record.requestId != null) {
      if (record.requestId != refreshRequestId) {
        return _outcome(PassengerRefreshResult.conflict);
      }
      if (currentDigest == nextRefreshTokenDigest) {
        return _outcome(PassengerRefreshResult.idempotentRetry);
      }
      return _outcome(PassengerRefreshResult.invalid);
    }
    if (record.generation < generation - 1 && record.requestId != null) {
      revoked = true;
      return _outcome(PassengerRefreshResult.replayed);
    }
    return _outcome(PassengerRefreshResult.invalid);
  }

  @override
  Future<void> revokeRefreshToken({
    required String refreshTokenDigest,
    required DateTime now,
  }) async {
    if (tokens.containsKey(refreshTokenDigest)) revoked = true;
  }

  @override
  Future<bool> isSessionActive({
    required String passengerId,
    required String sessionId,
  }) async => !revoked && this.sessionId == sessionId;

  @override
  Future<PassengerActivityResult> recordActivity({
    required String passengerId,
    required String? sessionId,
    required String eventId,
    required String activityType,
    required DateTime now,
  }) async {
    if (sessionId != null &&
        !await isSessionActive(
          passengerId: passengerId,
          sessionId: sessionId,
        )) {
      return PassengerActivityResult.invalid;
    }
    final prior = activityEvents[eventId];
    if (prior != null) {
      return prior == '$passengerId|$sessionId|$activityType'
          ? PassengerActivityResult.duplicate
          : PassengerActivityResult.invalid;
    }
    activityEvents[eventId] = '$passengerId|$sessionId|$activityType';
    meaningfulActivityCount++;
    return PassengerActivityResult.recorded;
  }

  final Map<String, String> activityEvents = {};

  @override
  Future<bool> enforceInactivity({
    required String passengerId,
    required DateTime now,
  }) async => true;

  @override
  Future<int> deactivateDuePassengers({
    required DateTime now,
    int batchSize = 100,
  }) async => 0;

  PassengerRefreshOutcome _outcome(PassengerRefreshResult result) =>
      PassengerRefreshOutcome(
        result,
        principal:
            result == PassengerRefreshResult.invalid ||
                result == PassengerRefreshResult.conflict ||
                result == PassengerRefreshResult.replayed
            ? null
            : PassengerSessionPrincipal(
                passengerId: passengerId,
                username: username,
                authMethod: 'phone',
                sessionId: sessionId!,
              ),
      );
}

class _TokenRecord {
  _TokenRecord(this.generation);
  final int generation;
  String? requestId;
}
