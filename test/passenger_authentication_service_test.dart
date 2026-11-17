import 'package:bcrypt/bcrypt.dart';
import 'package:gocity6_backend/auth/driver_token_service.dart';
import 'package:gocity6_backend/auth/passenger_authentication_service.dart';
import 'package:gocity6_backend/auth/passenger_request_identity.dart';
import 'package:gocity6_backend/auth/passenger_token_service.dart';
import 'package:gocity6_backend/auth/passenger_phone_restriction_service.dart';
import 'package:test/test.dart';

class _PassengerRepository implements PassengerAuthRepository {
  _PassengerRepository(Iterable<PassengerAuthRecord> passengers)
    : _byId = {for (final passenger in passengers) passenger.id: passenger},
      _byUsername = {
        for (final passenger in passengers)
          if (passenger.username != null)
            passenger.username!.toLowerCase(): passenger,
      };

  final Map<String, PassengerAuthRecord> _byId;
  final Map<String, PassengerAuthRecord> _byUsername;

  @override
  Future<PassengerAuthRecord?> findById(String passengerId) async =>
      _byId[passengerId];

  @override
  Future<PassengerAuthRecord?> findByUsername(String username) async =>
      _byUsername[username.toLowerCase()];
}

class _PhoneRestrictionChecker implements PassengerPhoneRestrictionChecker {
  bool restricted = false;
  int reads = 0;

  @override
  Future<bool> hasActiveRestriction(String phoneE164) async {
    reads++;
    return restricted;
  }
}

class _InactivityChecker implements PassengerInactiveAccountChecker {
  bool active = true;
  int checks = 0;

  @override
  Future<bool> enforcePassengerInactivity(String passengerId) async {
    checks++;
    return active;
  }
}

class _SessionChecker implements PassengerSessionChecker {
  bool active = true;
  int checks = 0;

  @override
  Future<bool> isPassengerSessionActive({
    required String passengerId,
    required String sessionId,
  }) async {
    checks++;
    return active;
  }
}

void main() {
  const passengerSecret = 'test-passenger-signing-secret';
  const driverSecret = 'test-driver-signing-secret';
  final passwordHash = BCrypt.hashpw(
    'correct horse battery staple',
    BCrypt.gensalt(),
  );
  final repository = _PassengerRepository([
    PassengerAuthRecord(
      id: 'passenger-01',
      username: 'city6_passenger_01',
      passwordHash: passwordHash,
      status: 'active',
    ),
    PassengerAuthRecord(
      id: 'passenger-02',
      username: 'city6_passenger_02',
      passwordHash: passwordHash,
      status: 'active',
    ),
    PassengerAuthRecord(
      id: 'passenger-disabled',
      username: 'disabled',
      passwordHash: passwordHash,
      status: 'disabled',
    ),
    PassengerAuthRecord(
      id: 'phone-only-passenger',
      username: null,
      passwordHash: null,
      status: 'active',
      phoneE164: '+359888123456',
      phoneVerifiedAt: DateTime.utc(2026, 11, 1),
    ),
  ]);

  test(
    'accepts the correct password and rejects an incorrect password',
    () async {
      final validService = PassengerAuthenticationService(
        repository: repository,
      );
      final authenticated = await validService.authenticate(
        username: ' city6_passenger_01 ',
        password: 'correct horse battery staple',
      );

      expect(authenticated?.id, 'passenger-01');
      expect(authenticated?.username, 'city6_passenger_01');
      expect(
        await validService.authenticate(
          username: 'city6_passenger_01',
          password: 'incorrect',
        ),
        isNull,
      );
      expect(
        await validService.authenticate(
          username: 'unknown',
          password: 'anything',
        ),
        isNull,
      );
      expect(
        await validService.authenticate(
          username: 'disabled',
          password: 'correct horse battery staple',
        ),
        isNull,
      );
    },
  );

  test('Passenger JWT is role-separated from Driver JWT', () async {
    final passengerService = PassengerTokenService(secret: passengerSecret);
    final driverService = DriverTokenService(secret: driverSecret);
    final passengerToken = passengerService.createToken(
      passengerId: 'passenger-01',
      username: 'city6_passenger_01',
    );
    final driverToken = driverService.createToken(
      driverId: 'driver-01',
      username: 'driver',
    );

    expect(
      passengerService.verifyToken(passengerToken)?.passengerId,
      'passenger-01',
    );
    expect(driverService.verifyToken(passengerToken), isNull);

    final phoneToken = passengerService.createToken(
      passengerId: 'phone-only-passenger',
      username: null,
    );
    expect(passengerService.verifyToken(phoneToken)?.username, isNull);
    expect(passengerService.verifyToken(phoneToken)?.authMethod, 'phone');
    expect(driverService.verifyToken(phoneToken), isNull);
    expect(passengerService.verifyToken(driverToken), isNull);
  });

  test(
    'session resolution reloads current account status from repository',
    () async {
      final service = PassengerAuthenticationService(
        repository: repository,
        phoneRestrictionChecker: _PhoneRestrictionChecker(),
      );
      final active = await service.resolveActiveSession(
        passengerId: 'passenger-02',
      );
      final disabled = await service.resolveActiveSession(
        passengerId: 'passenger-disabled',
      );

      expect(active?.id, 'passenger-02');
      expect(disabled, isNull);
    },
  );

  test(
    'phone-only profiles restore sessions but cannot use legacy password login',
    () async {
      final service = PassengerAuthenticationService(
        repository: repository,
        phoneRestrictionChecker: _PhoneRestrictionChecker(),
      );
      expect(
        await service.authenticate(
          username: 'phone-only-passenger',
          password: 'anything',
        ),
        isNull,
      );
      final session = await service.resolveActiveSession(
        passengerId: 'phone-only-passenger',
      );
      expect(session?.id, 'phone-only-passenger');
      expect(session?.username, isNull);
      expect(session?.authMethod, 'phone');
    },
  );

  test(
    'verified restricted phone blocks login and existing sessions',
    () async {
      final checker = _PhoneRestrictionChecker()..restricted = true;
      final verifiedRepository = _PassengerRepository([
        PassengerAuthRecord(
          id: 'verified-passenger',
          username: 'verified',
          passwordHash: passwordHash,
          status: 'active',
          phoneE164: '+359888123456',
          phoneVerifiedAt: DateTime.utc(2026, 10, 31),
        ),
        PassengerAuthRecord(
          id: 'legacy-test-passenger',
          username: 'legacy-test',
          passwordHash: passwordHash,
          status: 'active',
        ),
      ]);
      final service = PassengerAuthenticationService(
        repository: verifiedRepository,
        phoneRestrictionChecker: checker,
      );

      expect(
        await service.authenticate(
          username: 'verified',
          password: 'correct horse battery staple',
        ),
        isNull,
      );
      expect(
        await service.resolveActiveSession(passengerId: 'verified-passenger'),
        isNull,
      );
      expect(
        (await service.authenticate(
          username: 'legacy-test',
          password: 'correct horse battery staple',
        ))?.id,
        'legacy-test-passenger',
      );
      expect(checker.reads, 2);
    },
  );

  test(
    'verified phone fails closed when restriction lookup is unavailable',
    () async {
      final verifiedRepository = _PassengerRepository([
        PassengerAuthRecord(
          id: 'verified-passenger',
          username: 'verified',
          passwordHash: passwordHash,
          status: 'active',
          phoneE164: '+359888123456',
          phoneVerifiedAt: DateTime.utc(2026, 10, 31),
        ),
      ]);
      final service = PassengerAuthenticationService(
        repository: verifiedRepository,
      );

      expect(
        await service.authenticate(
          username: 'verified',
          password: 'correct horse battery staple',
        ),
        isNull,
      );
      expect(
        await service.resolveActiveSession(passengerId: 'verified-passenger'),
        isNull,
      );
    },
  );

  test(
    'authorization resolver distinguishes anonymous and invalid tokens',
    () async {
      final service = PassengerAuthenticationService(repository: repository);
      final tokenService = PassengerTokenService(secret: passengerSecret);

      final anonymous = await resolvePassengerRequestIdentity(
        authorizationHeader: null,
        authenticationService: service,
        tokenService: tokenService,
      );
      final invalid = await resolvePassengerRequestIdentity(
        authorizationHeader: 'Bearer not-a-token',
        authenticationService: service,
        tokenService: tokenService,
      );

      expect(anonymous.state, PassengerIdentityState.anonymous);
      expect(invalid.state, PassengerIdentityState.invalid);
    },
  );

  test(
    'phone JWT session is revoked when verified phone is unlinked',
    () async {
      final tokenService = PassengerTokenService(secret: passengerSecret);
      final token = tokenService.createToken(
        passengerId: 'legacy-test-passenger',
        username: 'legacy-test',
        authMethod: 'phone',
      );
      final service = PassengerAuthenticationService(
        repository: _PassengerRepository([
          PassengerAuthRecord(
            id: 'legacy-test-passenger',
            username: 'legacy-test',
            passwordHash: passwordHash,
            status: 'active',
            phoneE164: '+359888123456',
            phoneVerifiedAt: null,
          ),
        ]),
        phoneRestrictionChecker: _PhoneRestrictionChecker(),
      );

      final resolved = await resolvePassengerRequestIdentity(
        authorizationHeader: 'Bearer $token',
        authenticationService: service,
        tokenService: tokenService,
      );
      expect(resolved.state, PassengerIdentityState.invalid);
    },
  );

  test(
    'six-month expiry is checked on password login and session restore',
    () async {
      final inactivity = _InactivityChecker()..active = false;
      final sessionChecker = _SessionChecker();
      final service = PassengerAuthenticationService(
        repository: repository,
        inactivityChecker: inactivity,
        sessionChecker: sessionChecker,
      );

      expect(
        await service.authenticate(
          username: 'city6_passenger_01',
          password: 'correct horse battery staple',
        ),
        isNull,
      );
      expect(
        await service.resolveActiveSession(
          passengerId: 'passenger-01',
          sessionId: 'a9a1a948-a731-46c8-a181-036c14a1a8c8',
        ),
        isNull,
      );
      expect(inactivity.checks, 2);
      expect(sessionChecker.checks, 0);
    },
  );

  test('new session JWT requires an active persisted session', () async {
    final inactivity = _InactivityChecker();
    final sessionChecker = _SessionChecker()..active = false;
    final service = PassengerAuthenticationService(
      repository: repository,
      inactivityChecker: inactivity,
      sessionChecker: sessionChecker,
    );

    final oldToken = await service.resolveActiveSession(
      passengerId: 'passenger-01',
    );
    final sessionToken = await service.resolveActiveSession(
      passengerId: 'passenger-01',
      sessionId: 'a9a1a948-a731-46c8-a181-036c14a1a8c8',
    );

    expect(oldToken?.id, 'passenger-01');
    expect(sessionToken, isNull);
    expect(inactivity.checks, 2);
    expect(sessionChecker.checks, 1);
  });
}
