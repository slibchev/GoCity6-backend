import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';

enum AdminNetworkMode { loopback, private }

final class AdminSecurityConfiguration {
  const AdminSecurityConfiguration({
    required this.networkMode,
    required this.allowedOrigins,
    required this.allowedCidrs,
    required this.csrfSecret,
    required this.secureCookie,
  });

  final AdminNetworkMode networkMode;
  final Set<String> allowedOrigins;
  final List<AdminIpCidr> allowedCidrs;
  final String csrfSecret;
  final bool secureCookie;

  String get cookieName => secureCookie
      ? '__Secure-city6_admin_session'
      : 'city6_admin_session_local';

  factory AdminSecurityConfiguration.fromEnvironment(
    Map<String, String> environment,
  ) {
    final modeValue = environment['CITY6_ADMIN_NETWORK_MODE'];
    final mode = switch (modeValue) {
      'loopback' => AdminNetworkMode.loopback,
      'private' => AdminNetworkMode.private,
      _ => throw const AdminSecurityConfigurationException(),
    };
    final csrfSecret = environment['CITY6_ADMIN_CSRF_SECRET'];
    if (csrfSecret == null ||
        csrfSecret.isEmpty ||
        utf8.encode(csrfSecret).length < 32 ||
        csrfSecret == environment['CITY6_PASSENGER_REFRESH_SECRET'] ||
        csrfSecret == environment['CITY6_DRIVER_JWT_SECRET'] ||
        csrfSecret == environment['CITY6_PHONE_RATE_LIMIT_SECRET'] ||
        csrfSecret == environment['CITY6_TEST_SMS_MOCK_SECRET'] ||
        csrfSecret == environment['TWILIO_API_KEY_SECRET']) {
      throw const AdminSecurityConfigurationException();
    }
    final origins = _parseOrigins(
      environment['CITY6_ADMIN_ALLOWED_ORIGINS'],
      mode,
    );
    final cidrs = mode == AdminNetworkMode.private
        ? _parseCidrs(environment['CITY6_ADMIN_ALLOWED_CIDRS'])
        : const <AdminIpCidr>[];
    final cookieValue = environment['CITY6_ADMIN_COOKIE_SECURE'];
    final secureCookie = mode == AdminNetworkMode.private;
    if (mode == AdminNetworkMode.private && cookieValue != 'true') {
      throw const AdminSecurityConfigurationException();
    }
    if (mode == AdminNetworkMode.loopback &&
        cookieValue != null &&
        cookieValue != 'false') {
      throw const AdminSecurityConfigurationException();
    }
    return AdminSecurityConfiguration(
      networkMode: mode,
      allowedOrigins: origins,
      allowedCidrs: cidrs,
      csrfSecret: csrfSecret,
      secureCookie: secureCookie,
    );
  }

  bool allowsAddress(InternetAddress? address) {
    if (address == null) return false;
    return switch (networkMode) {
      AdminNetworkMode.loopback => address.isLoopback,
      AdminNetworkMode.private => allowedCidrs.any(
        (cidr) => cidr.contains(address),
      ),
    };
  }

  bool allowsOrigin(String? origin) {
    if (origin == null || origin.isEmpty) return false;
    final normalized = _normalizeOrigin(origin);
    return normalized != null && allowedOrigins.contains(normalized);
  }
}

final class AdminSecurityConfigurationException implements Exception {
  const AdminSecurityConfigurationException();
}

final class AdminIpCidr {
  AdminIpCidr._(this.network, this.prefixLength);

  final InternetAddress network;
  final int prefixLength;

  static AdminIpCidr parse(String value) {
    final pieces = value.split('/');
    if (pieces.length != 2) throw const AdminSecurityConfigurationException();
    final address = InternetAddress.tryParse(pieces[0]);
    final prefix = int.tryParse(pieces[1]);
    if (address == null ||
        prefix == null ||
        prefix < 0 ||
        prefix > address.rawAddress.length * 8) {
      throw const AdminSecurityConfigurationException();
    }
    if (!_isRestrictedNetwork(address, prefix)) {
      throw const AdminSecurityConfigurationException();
    }
    return AdminIpCidr._(address, prefix);
  }

  bool contains(InternetAddress address) {
    final networkBytes = network.rawAddress;
    final addressBytes = address.rawAddress;
    if (networkBytes.length != addressBytes.length) return false;
    for (var bit = 0; bit < prefixLength; bit++) {
      final byteIndex = bit ~/ 8;
      final mask = 1 << (7 - (bit % 8));
      if ((networkBytes[byteIndex] & mask) !=
          (addressBytes[byteIndex] & mask)) {
        return false;
      }
    }
    return true;
  }
}

List<AdminIpCidr> _parseCidrs(String? source) {
  if (source == null || source.trim().isEmpty) {
    throw const AdminSecurityConfigurationException();
  }
  final values = source.split(',').map((value) => value.trim()).toList();
  if (values.any((value) => value.isEmpty)) {
    throw const AdminSecurityConfigurationException();
  }
  return List<AdminIpCidr>.unmodifiable(values.map(AdminIpCidr.parse));
}

Set<String> _parseOrigins(String? source, AdminNetworkMode mode) {
  if (source == null || source.trim().isEmpty) {
    throw const AdminSecurityConfigurationException();
  }
  final values = source.split(',').map((value) => value.trim()).toList();
  if (values.any((value) => value.isEmpty || value == '*')) {
    throw const AdminSecurityConfigurationException();
  }
  final normalized = <String>{};
  for (final value in values) {
    final origin = _normalizeOrigin(value);
    if (origin == null) throw const AdminSecurityConfigurationException();
    final uri = Uri.parse(origin);
    if (mode == AdminNetworkMode.private && uri.scheme != 'https') {
      throw const AdminSecurityConfigurationException();
    }
    if (mode == AdminNetworkMode.loopback && !_isLoopbackHost(uri.host)) {
      throw const AdminSecurityConfigurationException();
    }
    normalized.add(origin);
  }
  return Set<String>.unmodifiable(normalized);
}

String? _normalizeOrigin(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.hasScheme ||
      !uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.host.isEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    return null;
  }
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  if (uri.host == '*' || value.contains('*')) return null;
  return uri.origin;
}

bool _isLoopbackHost(String host) {
  if (host.toLowerCase() == 'localhost') return true;
  return InternetAddress.tryParse(host)?.isLoopback ?? false;
}

bool _isRestrictedNetwork(InternetAddress address, int prefixLength) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    final a = bytes[0];
    final b = bytes[1];
    return (a == 127 && prefixLength >= 8) ||
        (a == 10 && prefixLength >= 8) ||
        (a == 172 && b >= 16 && b <= 31 && prefixLength >= 12) ||
        (a == 192 && b == 168 && prefixLength >= 16);
  }
  if (bytes.length == 16) {
    return (address.isLoopback && prefixLength == 128) ||
        ((bytes[0] & 0xfe) == 0xfc && prefixLength >= 7);
  }
  return false;
}

InternetAddress? adminRemoteAddress(Request request) {
  final connectionInfo = request.context['shelf.io.connection_info'];
  if (connectionInfo == null) return null;
  try {
    final dynamic value = connectionInfo;
    final address = value.remoteAddress;
    return address is InternetAddress ? address : null;
  } on Object {
    return null;
  }
}

Handler adminSecurityHandler({
  required AdminSecurityConfiguration? configuration,
  required Handler inner,
  InternetAddress? Function(Request request)? remoteAddressForRequest,
}) {
  return (request) async {
    final config = configuration;
    if (config == null) {
      return _adminError(503, 'admin_auth_unavailable');
    }
    final address = (remoteAddressForRequest ?? adminRemoteAddress)(request);
    if (!config.allowsAddress(address)) {
      return _adminError(403, 'admin_network_forbidden');
    }

    final origin = request.headers['origin'];
    if ((origin != null && !config.allowsOrigin(origin)) ||
        ((request.method == 'OPTIONS' || request.method == 'POST') &&
            !config.allowsOrigin(origin))) {
      return _adminError(403, 'admin_origin_forbidden');
    }

    if (request.method == 'OPTIONS') {
      return Response(204, headers: _corsHeaders(origin!));
    }
    final response = await inner(request);
    return response.change(
      headers: {...response.headers, ..._corsHeaders(origin)},
    );
  };
}

Map<String, String> _corsHeaders(String? origin) {
  final headers = <String, String>{
    'Cache-Control': 'no-store',
    'Access-Control-Allow-Credentials': 'true',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type, X-CSRF-Token',
    'Vary': 'Origin',
  };
  if (origin case final allowedOrigin?) {
    headers['Access-Control-Allow-Origin'] = allowedOrigin;
  }
  return headers;
}

Response _adminError(int status, String code) => Response(
  status,
  body: '{"error":{"code":"$code"}}',
  headers: const {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  },
);
