import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:gocity6_backend/admin_auth/admin_auth_models.dart';
import 'package:gocity6_backend/admin_auth/admin_auth_repository.dart';
import 'package:gocity6_backend/admin_auth/admin_auth_routes.dart';
import 'package:gocity6_backend/admin_auth/admin_authentication_service.dart';
import 'package:gocity6_backend/admin_auth/admin_provisioning_service.dart';
import 'package:gocity6_backend/admin_auth/admin_security.dart';
import 'package:gocity6_backend/admin_auth/argon2_admin_password_hasher.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  group('Admin provisioning and sessions', () {
    late _MemoryAdminRepository repository;
    late _TestPasswordHasher hasher;
    late AdminAuthenticationService auth;
    late AdminProvisioningService provisioning;
    var now = DateTime.utc(2026, 12, 1);

    setUp(() async {
      repository = _MemoryAdminRepository();
      hasher = _TestPasswordHasher();
      auth = await AdminAuthenticationService.create(
        repository: repository,
        passwordHasher: hasher,
        csrfSecret: 'test-csrf-secret-that-is-never-reused-0001',
        random: Random(4),
        clock: () => now,
      );
      provisioning = AdminProvisioningService(
        repository: repository,
        passwordHasher: hasher,
        clock: () => now,
      );
    });

    test(
      'bootstrap enforces six characters and one normalized profile',
      () async {
        await expectLater(
          provisioning.bootstrap(
            username: 'admin',
            password: '12345',
            passwordConfirmation: '12345',
          ),
          throwsA(
            isA<AdminCredentialValidationException>().having(
              (error) => error.code,
              'code',
              'password_too_short',
            ),
          ),
        );
        expect(
          await provisioning.bootstrap(
            username: '  City6Admin ',
            password: 'six-char-password',
            passwordConfirmation: 'six-char-password',
          ),
          isTrue,
        );
        expect(repository.account?.username, 'City6Admin');
        expect(repository.account?.usernameNormalized, 'city6admin');
        expect(
          await provisioning.bootstrap(
            username: 'other',
            password: 'six-char-password',
            passwordConfirmation: 'six-char-password',
          ),
          isFalse,
        );
        expect(repository.audit, contains('account_bootstrapped'));
      },
    );

    test(
      'login normalizes username and emits one generic failure path',
      () async {
        await provisioning.bootstrap(
          username: 'City6Admin',
          password: 'correct-password',
          passwordConfirmation: 'correct-password',
        );
        expect(
          await auth.login(username: 'CITY6ADMIN', password: 'wrong-password'),
          isNull,
        );
        expect(
          await auth.login(username: 'unknown', password: 'wrong-password'),
          isNull,
        );
        expect(repository.audit.where((e) => e == 'login_failed').length, 2);
        final session = await auth.login(
          username: '  CITY6ADMIN ',
          password: 'correct-password',
        );
        expect(session?.principal.username, 'City6Admin');
        expect(repository.audit, contains('login_succeeded'));
        expect(repository.sessions.keys.single, isNot(session?.sessionToken));
      },
    );

    test(
      'multiple persistent sessions and logout revoke only current session',
      () async {
        await provisioning.bootstrap(
          username: 'admin',
          password: 'correct-password',
          passwordConfirmation: 'correct-password',
        );
        final sessions = await Future.wait([
          auth.login(username: 'ADMIN', password: 'correct-password'),
          auth.login(username: 'admin', password: 'correct-password'),
        ]);
        final first = sessions[0]!;
        final second = sessions[1]!;
        expect(first.sessionToken, isNot(second.sessionToken));
        now = DateTime.utc(2050, 12, 1);
        expect(await auth.restoreSession(first.sessionToken), isNotNull);
        expect(
          await auth.logout(
            sessionToken: first.sessionToken,
            csrfToken: 'invalid-csrf',
          ),
          AdminLogoutResult.invalidCsrf,
        );
        expect(
          await auth.logout(
            sessionToken: first.sessionToken,
            csrfToken: first.csrfToken,
          ),
          AdminLogoutResult.revoked,
        );
        expect(await auth.restoreSession(first.sessionToken), isNull);
        expect(await auth.restoreSession(second.sessionToken), isNotNull);
        expect(repository.audit, contains('session_logged_out'));
      },
    );

    test(
      'password recovery revokes all sessions and leaves audit history',
      () async {
        await provisioning.bootstrap(
          username: 'admin',
          password: 'old-password',
          passwordConfirmation: 'old-password',
        );
        final one = (await auth.login(
          username: 'admin',
          password: 'old-password',
        ))!;
        final two = (await auth.login(
          username: 'admin',
          password: 'old-password',
        ))!;
        expect(
          await provisioning.recoverPassword(
            password: 'new-password',
            passwordConfirmation: 'new-password',
          ),
          isTrue,
        );
        expect(await auth.restoreSession(one.sessionToken), isNull);
        expect(await auth.restoreSession(two.sessionToken), isNull);
        expect(
          await auth.login(username: 'admin', password: 'new-password'),
          isNotNull,
        );
        expect(repository.audit, contains('password_recovered'));
      },
    );

    test(
      'administrative revocation invalidates one specified session',
      () async {
        await provisioning.bootstrap(
          username: 'admin',
          password: 'correct-password',
          passwordConfirmation: 'correct-password',
        );
        final session = (await auth.login(
          username: 'admin',
          password: 'correct-password',
        ))!;
        expect(
          await provisioning.revokeCompromisedSession(
            sessionId: session.principal.sessionId,
            reason: 'administrative',
          ),
          isTrue,
        );
        expect(await auth.restoreSession(session.sessionToken), isNull);
        expect(repository.audit, contains('session_revoked'));
        await expectLater(
          provisioning.revokeCompromisedSession(
            sessionId: 'not-a-uuid',
            reason: 'administrative',
          ),
          throwsA(isA<AdminCredentialValidationException>()),
        );
      },
    );

    test(
      'login verified against a superseded password cannot create session',
      () async {
        await provisioning.bootstrap(
          username: 'admin',
          password: 'old-password',
          passwordConfirmation: 'old-password',
        );
        repository.beforeCreateSession = () {
          repository.account = AdminAccount(
            id: 1,
            username: 'admin',
            usernameNormalized: 'admin',
            passwordHash: hasher.encode('new-password'),
          );
        };
        expect(
          await auth.login(username: 'admin', password: 'old-password'),
          isNull,
        );
        expect(repository.sessions, isEmpty);
      },
    );
  });

  group('Admin security configuration', () {
    test('loopback mode allows only local origins and local peers', () {
      final configuration = AdminSecurityConfiguration.fromEnvironment({
        'CITY6_ADMIN_NETWORK_MODE': 'loopback',
        'CITY6_ADMIN_ALLOWED_ORIGINS': 'http://localhost:5173',
        'CITY6_ADMIN_CSRF_SECRET': 'test-csrf-secret-that-is-never-reused-0001',
      });
      expect(configuration.secureCookie, isFalse);
      expect(configuration.cookieName, 'city6_admin_session_local');
      expect(configuration.allowsOrigin('http://localhost:5173'), isTrue);
      expect(configuration.allowsOrigin('http://localhost:5174'), isFalse);
      expect(configuration.allowsAddress(InternetAddress.loopbackIPv4), isTrue);
      expect(
        configuration.allowsAddress(InternetAddress('192.168.1.20')),
        isFalse,
      );
    });

    test('private mode requires HTTPS, private CIDRs and secure cookies', () {
      final configuration = AdminSecurityConfiguration.fromEnvironment({
        'CITY6_ADMIN_NETWORK_MODE': 'private',
        'CITY6_ADMIN_ALLOWED_ORIGINS': 'https://admin.city6.internal',
        'CITY6_ADMIN_ALLOWED_CIDRS': '10.20.0.0/16,fd20::/8',
        'CITY6_ADMIN_CSRF_SECRET': 'test-csrf-secret-that-is-never-reused-0001',
        'CITY6_ADMIN_COOKIE_SECURE': 'true',
      });
      expect(configuration.secureCookie, isTrue);
      expect(configuration.cookieName, '__Secure-city6_admin_session');
      expect(configuration.allowsAddress(InternetAddress('10.20.4.5')), isTrue);
      expect(
        configuration.allowsAddress(InternetAddress('10.21.4.5')),
        isFalse,
      );
      expect(
        () => AdminSecurityConfiguration.fromEnvironment({
          'CITY6_ADMIN_NETWORK_MODE': 'private',
          'CITY6_ADMIN_ALLOWED_ORIGINS': 'https://admin.city6.internal',
          'CITY6_ADMIN_ALLOWED_CIDRS': '0.0.0.0/0',
          'CITY6_ADMIN_CSRF_SECRET':
              'test-csrf-secret-that-is-never-reused-0001',
          'CITY6_ADMIN_COOKIE_SECURE': 'true',
        }),
        throwsA(isA<AdminSecurityConfigurationException>()),
      );
      expect(
        () => AdminSecurityConfiguration.fromEnvironment({
          'CITY6_ADMIN_NETWORK_MODE': 'private',
          'CITY6_ADMIN_ALLOWED_ORIGINS': 'https://admin.city6.internal',
          'CITY6_ADMIN_ALLOWED_CIDRS': '127.0.0.1/0',
          'CITY6_ADMIN_CSRF_SECRET':
              'test-csrf-secret-that-is-never-reused-0001',
          'CITY6_ADMIN_COOKIE_SECURE': 'true',
        }),
        throwsA(isA<AdminSecurityConfigurationException>()),
      );
    });

    test('invalid or wildcard configuration fails closed', () {
      expect(
        () => AdminSecurityConfiguration.fromEnvironment({
          'CITY6_ADMIN_NETWORK_MODE': 'loopback',
          'CITY6_ADMIN_ALLOWED_ORIGINS': '*',
          'CITY6_ADMIN_CSRF_SECRET':
              'test-csrf-secret-that-is-never-reused-0001',
        }),
        throwsA(isA<AdminSecurityConfigurationException>()),
      );
      expect(
        () => AdminSecurityConfiguration.fromEnvironment({
          'CITY6_ADMIN_NETWORK_MODE': 'loopback',
          'CITY6_ADMIN_ALLOWED_ORIGINS': 'https://public.example',
          'CITY6_ADMIN_CSRF_SECRET':
              'test-csrf-secret-that-is-never-reused-0001',
        }),
        throwsA(isA<AdminSecurityConfigurationException>()),
      );
    });
  });

  group('Admin HTTP routes', () {
    late _MemoryAdminRepository repository;
    late _TestPasswordHasher hasher;
    late AdminAuthenticationService auth;
    late AdminSecurityConfiguration configuration;
    late Handler handler;

    setUp(() async {
      repository = _MemoryAdminRepository();
      hasher = _TestPasswordHasher();
      configuration = AdminSecurityConfiguration.fromEnvironment({
        'CITY6_ADMIN_NETWORK_MODE': 'loopback',
        'CITY6_ADMIN_ALLOWED_ORIGINS': 'http://localhost:5173',
        'CITY6_ADMIN_CSRF_SECRET': 'test-csrf-secret-that-is-never-reused-0001',
      });
      auth = await AdminAuthenticationService.create(
        repository: repository,
        passwordHasher: hasher,
        csrfSecret: configuration.csrfSecret,
      );
      await AdminProvisioningService(
        repository: repository,
        passwordHasher: hasher,
      ).bootstrap(
        username: 'Admin',
        password: 'correct-password',
        passwordConfirmation: 'correct-password',
      );
      final routes = createAdminAuthHandler(
        service: auth,
        configuration: configuration,
      );
      handler = (request) => routes(
        request.change(
          context: {'shelf.io.connection_info': _TestConnectionInfo()},
        ),
      );
    });

    test(
      'login sets persistent HttpOnly cookie and returns no raw token',
      () async {
        final response = await handler(
          Request(
            'POST',
            Uri.parse('http://localhost/admin/v1/auth/login'),
            headers: {
              'content-type': 'application/json',
              'origin': 'http://localhost:5173',
            },
            body: jsonEncode({
              'username': 'admin',
              'password': 'correct-password',
            }),
          ),
        );
        final body = jsonDecode(await response.readAsString()) as Map;
        final cookie = response.headers['set-cookie']!;
        expect(response.statusCode, 200);
        expect(response.headers['cache-control'], 'no-store');
        expect(cookie, contains('HttpOnly'));
        expect(cookie, contains('SameSite=Strict'));
        expect(cookie, contains('Path=/admin/v1'));
        expect(cookie, contains('Max-Age=31536000'));
        expect(cookie, isNot(contains('Secure')));
        expect(cookie, isNot(contains('Domain=')));
        expect(body['admin']['username'], 'Admin');
        expect(body, contains('csrfToken'));
        expect(body, isNot(contains('sessionToken')));
        expect(
          response.headers['access-control-allow-origin'],
          'http://localhost:5173',
        );
        expect(response.headers['access-control-allow-credentials'], 'true');
      },
    );

    test(
      'session restores on valid cookie; logout clears only that cookie',
      () async {
        final login = await handler(
          Request(
            'POST',
            Uri.parse('http://localhost/admin/v1/auth/login'),
            headers: {
              'content-type': 'application/json',
              'origin': 'http://localhost:5173',
            },
            body: jsonEncode({
              'username': 'admin',
              'password': 'correct-password',
            }),
          ),
        );
        final loginBody = jsonDecode(await login.readAsString()) as Map;
        final cookie = login.headers['set-cookie']!.split(';').first;
        final cookieToken = cookie.substring(cookie.indexOf('=') + 1);
        final session = await handler(
          Request(
            'GET',
            Uri.parse('http://localhost/admin/v1/auth/session'),
            headers: {'cookie': cookie},
          ),
        );
        expect(session.statusCode, 200);
        expect(session.headers['cache-control'], 'no-store');
        expect(session.headers['set-cookie'], contains('Max-Age=31536000'));
        final logout = await handler(
          Request(
            'POST',
            Uri.parse('http://localhost/admin/v1/auth/logout'),
            headers: {
              'origin': 'http://localhost:5173',
              'cookie': cookie,
              'x-csrf-token': loginBody['csrfToken'] as String,
            },
          ),
        );
        expect(logout.statusCode, 204);
        expect(logout.headers['set-cookie'], contains('Max-Age=0'));
        expect(await auth.restoreSession(cookieToken), isNull);
      },
    );

    test(
      'origin, network, authorization header and missing config fail closed',
      () async {
        final wrongOrigin = await handler(
          Request(
            'POST',
            Uri.parse('http://localhost/admin/v1/auth/login'),
            headers: {
              'content-type': 'application/json',
              'origin': 'http://evil.example',
            },
            body: jsonEncode({
              'username': 'admin',
              'password': 'correct-password',
            }),
          ),
        );
        expect(wrongOrigin.statusCode, 403);
        final driverBearer = await handler(
          Request(
            'GET',
            Uri.parse('http://localhost/admin/v1/auth/session'),
            headers: {'authorization': 'Bearer not-an-admin-session'},
          ),
        );
        expect(driverBearer.statusCode, 401);
        final secured = adminSecurityHandler(
          configuration: configuration,
          inner: (_) async => Response.ok('unexpected'),
          remoteAddressForRequest: (_) => InternetAddress('192.168.0.8'),
        );
        expect(
          (await secured(
            Request(
              'OPTIONS',
              Uri.parse('http://localhost/admin/v1/auth/login'),
              headers: {
                'origin': 'http://localhost:5173',
                'x-forwarded-for': '127.0.0.1',
              },
            ),
          )).statusCode,
          403,
        );
        final privateConfiguration = AdminSecurityConfiguration.fromEnvironment(
          {
            'CITY6_ADMIN_NETWORK_MODE': 'private',
            'CITY6_ADMIN_ALLOWED_ORIGINS': 'https://admin.city6.internal',
            'CITY6_ADMIN_ALLOWED_CIDRS': '10.20.0.0/16',
            'CITY6_ADMIN_CSRF_SECRET':
                'test-csrf-secret-that-is-never-reused-0001',
            'CITY6_ADMIN_COOKIE_SECURE': 'true',
          },
        );
        final privateRoutes = createAdminAuthHandler(
          service: auth,
          configuration: privateConfiguration,
        );
        final secureLoginRequest =
            Request(
              'POST',
              Uri.parse('http://admin-backend/admin/v1/auth/login'),
              headers: {
                'content-type': 'application/json',
                'origin': 'https://admin.city6.internal',
              },
              body: jsonEncode({
                'username': 'admin',
                'password': 'correct-password',
              }),
            ).change(
              context: {
                'shelf.io.connection_info': _TestConnectionInfo(
                  InternetAddress('10.20.1.15'),
                ),
              },
            );
        final secureLogin = await adminSecurityHandler(
          configuration: privateConfiguration,
          inner: privateRoutes,
          remoteAddressForRequest: (_) => InternetAddress('10.20.1.15'),
        )(secureLoginRequest);
        expect(secureLogin.statusCode, 200);
        expect(secureLogin.headers['set-cookie'], contains('; Secure'));
        expect(secureLogin.headers['set-cookie'], startsWith('__Secure-'));
        final disabled = createAdminAuthHandler(
          service: auth,
          configuration: null,
        );
        final unavailable = await disabled(
          Request('GET', Uri.parse('http://localhost/admin/v1/auth/session')),
        );
        expect(unavailable.statusCode, 503);
        expect(unavailable.headers['cache-control'], 'no-store');
      },
    );

    test(
      'logout failure never returns success or clears credentials',
      () async {
        final session = (await auth.login(
          username: 'admin',
          password: 'correct-password',
        ))!;
        repository.failRevocation = true;
        final response = await handler(
          Request(
            'POST',
            Uri.parse('http://localhost/admin/v1/auth/logout'),
            headers: {
              'origin': 'http://localhost:5173',
              'cookie': '${configuration.cookieName}=${session.sessionToken}',
              'x-csrf-token': session.csrfToken,
            },
          ),
        );
        expect(response.statusCode, 500);
        expect(response.headers['set-cookie'], isNull);
      },
    );
  });
}

final class _TestConnectionInfo {
  _TestConnectionInfo([InternetAddress? address])
    : remoteAddress = address ?? InternetAddress.loopbackIPv4;

  final InternetAddress remoteAddress;
}

final class _MemoryAdminRepository implements AdminAuthRepository {
  AdminAccount? account;
  final Map<String, _MemoryAdminSession> sessions = {};
  final List<String> audit = [];
  void Function()? beforeCreateSession;
  bool failRevocation = false;

  @override
  Future<AdminAccount?> findAccountByNormalizedUsername(String username) async {
    final value = account;
    return value?.usernameNormalized == username ? value : null;
  }

  @override
  Future<AdminSessionPrincipal?> findActiveSessionByTokenDigest(
    String tokenDigest,
  ) async {
    final session = sessions[tokenDigest];
    final value = account;
    if (session == null || session.revoked || value == null) return null;
    return AdminSessionPrincipal(
      adminId: session.adminId,
      username: value.username,
      sessionId: session.id,
    );
  }

  @override
  Future<bool> createSession({
    required String sessionId,
    required int adminId,
    required String tokenDigest,
    required String expectedPasswordHash,
    required DateTime createdAt,
  }) async {
    beforeCreateSession?.call();
    if (account?.passwordHash != expectedPasswordHash) return false;
    sessions[tokenDigest] = _MemoryAdminSession(sessionId, adminId);
    audit.add('login_succeeded');
    return true;
  }

  @override
  Future<void> recordLoginFailure({required DateTime occurredAt}) async {
    audit.add('login_failed');
  }

  @override
  Future<bool> createInitialAdmin({
    required String username,
    required String usernameNormalized,
    required String passwordHash,
    required DateTime createdAt,
  }) async {
    if (account != null) return false;
    account = AdminAccount(
      id: 1,
      username: username,
      usernameNormalized: usernameNormalized,
      passwordHash: passwordHash,
    );
    audit.add('account_bootstrapped');
    return true;
  }

  @override
  Future<bool> recoverAdminPassword({
    required String passwordHash,
    required DateTime recoveredAt,
  }) async {
    final value = account;
    if (value == null) return false;
    account = AdminAccount(
      id: value.id,
      username: value.username,
      usernameNormalized: value.usernameNormalized,
      passwordHash: passwordHash,
    );
    for (final session in sessions.values) {
      session.revoked = true;
    }
    audit.add('password_recovered');
    return true;
  }

  @override
  Future<AdminSessionRevocationResult> revokeSessionByTokenDigest({
    required String tokenDigest,
    required DateTime revokedAt,
  }) async {
    if (failRevocation) throw StateError('synthetic repository failure');
    final session = sessions[tokenDigest];
    if (session == null || session.revoked) {
      return AdminSessionRevocationResult.notFound;
    }
    session.revoked = true;
    audit.add('session_logged_out');
    return AdminSessionRevocationResult.revoked;
  }

  @override
  Future<bool> revokeSessionById({
    required String sessionId,
    required DateTime revokedAt,
    required String reason,
  }) async {
    for (final session in sessions.values) {
      if (session.id == sessionId && !session.revoked) {
        session.revoked = true;
        audit.add('session_revoked');
        return true;
      }
    }
    return false;
  }
}

final class _MemoryAdminSession {
  _MemoryAdminSession(this.id, this.adminId);

  final String id;
  final int adminId;
  bool revoked = false;
}

final class _TestPasswordHasher implements AdminPasswordHasher {
  String encode(String password) =>
      'test-hash:${sha256.convert(utf8.encode(password))}';

  @override
  Future<String> hash(String password) async => encode(password);

  @override
  Future<bool> verify(String password, String encodedHash) async =>
      encode(password) == encodedHash;
}
