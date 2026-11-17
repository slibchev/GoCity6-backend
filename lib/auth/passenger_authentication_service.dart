import 'package:bcrypt/bcrypt.dart';

import 'passenger_phone_restriction_service.dart';

class PassengerAuthRecord {
  const PassengerAuthRecord({
    required this.id,
    required this.username,
    required this.passwordHash,
    required this.status,
    this.phoneE164,
    this.phoneVerifiedAt,
  });

  final String id;
  final String? username;
  final String? passwordHash;
  final String status;
  final String? phoneE164;
  final DateTime? phoneVerifiedAt;

  bool get isActive => status == 'active';
}

abstract interface class PassengerAuthRepository {
  Future<PassengerAuthRecord?> findByUsername(String username);
  Future<PassengerAuthRecord?> findById(String passengerId);
}

abstract interface class PassengerInactiveAccountChecker {
  Future<bool> enforcePassengerInactivity(String passengerId);
}

abstract interface class PassengerSessionChecker {
  Future<bool> isPassengerSessionActive({
    required String passengerId,
    required String sessionId,
  });
}

class AuthenticatedPassenger {
  const AuthenticatedPassenger({
    required this.id,
    required this.username,
    required this.authMethod,
    this.sessionId,
  });

  final String id;
  final String? username;
  final String authMethod;
  final String? sessionId;
}

class PassengerAuthenticationService {
  const PassengerAuthenticationService({
    required this.repository,
    this.phoneRestrictionChecker,
    this.inactivityChecker,
    this.sessionChecker,
  });

  final PassengerAuthRepository repository;
  final PassengerPhoneRestrictionChecker? phoneRestrictionChecker;
  final PassengerInactiveAccountChecker? inactivityChecker;
  final PassengerSessionChecker? sessionChecker;

  Future<AuthenticatedPassenger?> authenticate({
    required String username,
    required String password,
  }) async {
    final normalizedUsername = username.trim();
    if (normalizedUsername.isEmpty || password.isEmpty) {
      return null;
    }

    final passenger = await repository.findByUsername(normalizedUsername);
    if (passenger == null ||
        !passenger.isActive ||
        passenger.username == null ||
        passenger.passwordHash == null) {
      return null;
    }

    final inactivity = inactivityChecker;
    if (inactivity != null &&
        !await inactivity.enforcePassengerInactivity(passenger.id)) {
      return null;
    }

    try {
      if (!BCrypt.checkpw(password, passenger.passwordHash!)) {
        return null;
      }
    } catch (_) {
      return null;
    }

    if (await _hasApplicablePhoneRestriction(passenger)) {
      return null;
    }

    return AuthenticatedPassenger(
      id: passenger.id,
      username: passenger.username,
      authMethod: 'password',
    );
  }

  /// Resolves the token subject against PostgreSQL on each authenticated
  /// request so disabled accounts lose access without waiting for token expiry.
  Future<AuthenticatedPassenger?> resolveActiveSession({
    required String passengerId,
    String? authMethod,
    String? sessionId,
  }) async {
    final inactivity = inactivityChecker;
    if (inactivity != null &&
        !await inactivity.enforcePassengerInactivity(passengerId)) {
      return null;
    }
    final passenger = await repository.findById(passengerId);
    if (passenger == null || !passenger.isActive) {
      return null;
    }
    if (sessionId != null) {
      final sessions = sessionChecker;
      if (sessions == null ||
          !await sessions.isPassengerSessionActive(
            passengerId: passengerId,
            sessionId: sessionId,
          )) {
        return null;
      }
    }
    if (authMethod == 'phone' &&
        (passenger.phoneE164 == null || passenger.phoneVerifiedAt == null)) {
      return null;
    }
    if (await _hasApplicablePhoneRestriction(passenger)) {
      return null;
    }

    return AuthenticatedPassenger(
      id: passenger.id,
      username: passenger.username,
      authMethod:
          authMethod ?? (passenger.username == null ? 'phone' : 'password'),
      sessionId: sessionId,
    );
  }

  Future<bool> _hasApplicablePhoneRestriction(
    PassengerAuthRecord passenger,
  ) async {
    if (passenger.phoneVerifiedAt == null) {
      return false;
    }

    final phoneE164 = passenger.phoneE164;
    final restrictionChecker = phoneRestrictionChecker;
    if (phoneE164 == null || restrictionChecker == null) {
      return true;
    }

    return restrictionChecker.hasActiveRestriction(phoneE164);
  }
}
