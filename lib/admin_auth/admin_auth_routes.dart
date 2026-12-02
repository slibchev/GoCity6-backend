import 'dart:async';
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'admin_authentication_service.dart';
import 'admin_security.dart';

Handler createAdminAuthHandler({
  required AdminAuthenticationService? service,
  required AdminSecurityConfiguration? configuration,
}) {
  final router = Router();
  router.post('/admin/v1/auth/login', (Request request) async {
    final auth = service;
    if (auth == null) return _error(503, 'admin_auth_unavailable');
    final body = await _readJsonObject(request);
    if (body == null ||
        body['username'] is! String ||
        body['password'] is! String) {
      return _error(400, 'invalid_request');
    }
    final username = body['username'] as String;
    final password = body['password'] as String;
    if (username.runes.length > 255) {
      return _error(400, 'invalid_request');
    }
    try {
      final authenticated = await auth.login(
        username: username,
        password: password,
      );
      if (authenticated == null) return _error(401, 'invalid_credentials');
      return _json(
        200,
        {
          'admin': {'username': authenticated.principal.username},
          'csrfToken': authenticated.csrfToken,
        },
        headers: {
          'Set-Cookie': _sessionCookie(
            authenticated.sessionToken,
            configuration!,
          ),
        },
      );
    } on Object {
      return _error(500, 'admin_auth_failed');
    }
  });

  router.get('/admin/v1/auth/session', (Request request) async {
    final auth = service;
    if (auth == null) return _error(503, 'admin_auth_unavailable');
    final token = _sessionTokenFromRequest(request, configuration!);
    if (token == null) return _error(401, 'admin_session_invalid');
    try {
      final principal = await auth.restoreSession(token);
      if (principal == null) return _error(401, 'admin_session_invalid');
      return _json(
        200,
        {
          'admin': {'username': principal.username},
          'csrfToken': auth.csrfTokenFor(token),
        },
        headers: {'Set-Cookie': _sessionCookie(token, configuration)},
      );
    } on Object {
      return _error(500, 'admin_session_unavailable');
    }
  });

  router.post('/admin/v1/auth/logout', (Request request) async {
    final auth = service;
    if (auth == null) return _error(503, 'admin_auth_unavailable');
    final token = _sessionTokenFromRequest(request, configuration!);
    if (token == null) return _error(401, 'admin_session_invalid');
    final csrf = request.headers['x-csrf-token'];
    if (csrf == null || csrf.isEmpty) return _error(403, 'csrf_invalid');
    try {
      final result = await auth.logout(sessionToken: token, csrfToken: csrf);
      return switch (result) {
        AdminLogoutResult.revoked => Response(
          204,
          headers: {
            ..._noStoreHeaders,
            'Set-Cookie': _expiredSessionCookie(configuration),
          },
        ),
        AdminLogoutResult.alreadyInactive => _error(
          401,
          'admin_session_invalid',
        ),
        AdminLogoutResult.invalidCsrf => _error(403, 'csrf_invalid'),
      };
    } on Object {
      // Do not report logout as successful unless the revocation transaction
      // and its audit event both committed.
      return _error(500, 'admin_logout_failed');
    }
  });

  final routes = router.call;
  return adminSecurityHandler(configuration: configuration, inner: routes);
}

String? _sessionTokenFromRequest(
  Request request,
  AdminSecurityConfiguration configuration,
) {
  final cookieHeader = request.headers['cookie'];
  if (cookieHeader == null) return null;
  String? token;
  for (final part in cookieHeader.split(';')) {
    final separator = part.indexOf('=');
    if (separator <= 0) continue;
    if (part.substring(0, separator).trim() != configuration.cookieName) {
      continue;
    }
    if (token != null) return null;
    token = part.substring(separator + 1).trim();
  }
  return token;
}

String _sessionCookie(String token, AdminSecurityConfiguration configuration) =>
    '${configuration.cookieName}=$token; Path=/admin/v1; HttpOnly; SameSite=Strict; '
    'Max-Age=31536000${configuration.secureCookie ? '; Secure' : ''}';

String _expiredSessionCookie(AdminSecurityConfiguration configuration) =>
    '${configuration.cookieName}=; Path=/admin/v1; HttpOnly; SameSite=Strict; '
    'Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT'
    '${configuration.secureCookie ? '; Secure' : ''}';

Future<Map<String, dynamic>?> _readJsonObject(Request request) async {
  final contentType = request.headers['content-type']?.split(';').first.trim();
  if (contentType != 'application/json') return null;
  final declaredLength = int.tryParse(request.headers['content-length'] ?? '');
  if (declaredLength != null && declaredLength > 16 * 1024) return null;
  final bytes = <int>[];
  final iterator = StreamIterator<List<int>>(request.read());
  try {
    while (await iterator.moveNext()) {
      final chunk = iterator.current;
      if (bytes.length + chunk.length > 16 * 1024) {
        await iterator.cancel();
        return null;
      }
      bytes.addAll(chunk);
    }
  } finally {
    await iterator.cancel();
  }
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

const _noStoreHeaders = {
  'Cache-Control': 'no-store',
  'Content-Type': 'application/json; charset=utf-8',
};

Response _json(
  int status,
  Map<String, Object?> body, {
  Map<String, String> headers = const {},
}) => Response(
  status,
  body: jsonEncode(body),
  headers: {..._noStoreHeaders, ...headers},
);

Response _error(int status, String code) => _json(status, {
  'error': {'code': code},
});
