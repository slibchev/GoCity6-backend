import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

enum SmsVerificationCheckResult { approved, rejected, notFound }

class SmsVerificationProviderException implements Exception {
  const SmsVerificationProviderException({required this.resultUnknown});

  /// True when the request may have reached Twilio but its response was lost.
  final bool resultUnknown;
}

abstract interface class SmsVerificationProvider {
  Future<void> startVerification({
    required String phoneE164,
    required String challengeId,
  });

  Future<SmsVerificationCheckResult> checkVerification({
    required String phoneE164,
    required String challengeId,
    required String code,
  });
}

/// Twilio Verify V2 adapter. The API key credentials and Verify Service SID
/// are supplied only from Backend configuration; neither request values nor
/// provider responses are logged.
class TwilioVerifyProvider implements SmsVerificationProvider {
  TwilioVerifyProvider({
    required String apiKeySid,
    required String apiKeySecret,
    required String verifyServiceSid,
    http.Client? client,
    this.timeout = const Duration(seconds: 8),
  }) : _apiKeySid = apiKeySid,
       _apiKeySecret = apiKeySecret,
       _verifyServiceSid = verifyServiceSid,
       _client = client ?? http.Client(),
       _ownsClient = client == null {
    if (apiKeySid.isEmpty || apiKeySecret.isEmpty || verifyServiceSid.isEmpty) {
      throw ArgumentError('Twilio Verify configuration is incomplete.');
    }
  }

  final String _apiKeySid;
  final String _apiKeySecret;
  final String _verifyServiceSid;
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final Map<String, String> _headers = const {
    'Content-Type': 'application/x-www-form-urlencoded',
  };

  Uri get _baseUri =>
      Uri.https('verify.twilio.com', '/v2/Services/$_verifyServiceSid');

  String get _authorization =>
      'Basic ${base64Encode(utf8.encode('$_apiKeySid:$_apiKeySecret'))}';

  @override
  Future<void> startVerification({
    required String phoneE164,
    required String challengeId,
  }) async {
    final response = await _post(
      _baseUri.replace(path: '${_baseUri.path}/Verifications'),
      {'To': phoneE164, 'Channel': 'sms'},
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SmsVerificationProviderException(
        resultUnknown: response.statusCode >= 500 || response.statusCode == 408,
      );
    }
    final body = _decode(response.body);
    if (body['status'] != 'pending') {
      throw const SmsVerificationProviderException(resultUnknown: false);
    }
  }

  @override
  Future<SmsVerificationCheckResult> checkVerification({
    required String phoneE164,
    required String challengeId,
    required String code,
  }) async {
    final response = await _post(
      _baseUri.replace(path: '${_baseUri.path}/VerificationCheck'),
      {'To': phoneE164, 'Code': code},
    );
    if (response.statusCode == 404) {
      return SmsVerificationCheckResult.notFound;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SmsVerificationProviderException(
        resultUnknown: response.statusCode >= 500 || response.statusCode == 408,
      );
    }
    final body = _decode(response.body);
    return switch (body['status']) {
      'approved' => SmsVerificationCheckResult.approved,
      'pending' => SmsVerificationCheckResult.rejected,
      _ => SmsVerificationCheckResult.notFound,
    };
  }

  Future<http.Response> _post(Uri uri, Map<String, String> body) async {
    final abort = Completer<void>();
    final request =
        http.AbortableRequest('POST', uri, abortTrigger: abort.future)
          ..headers.addAll(_headers)
          ..headers['Authorization'] = _authorization
          ..bodyFields = body;
    try {
      Future<http.Response> sendAndRead() async =>
          http.Response.fromStream(await _client.send(request));
      return await sendAndRead().timeout(timeout);
    } on TimeoutException {
      if (!abort.isCompleted) abort.complete();
      throw const SmsVerificationProviderException(resultUnknown: true);
    } on SmsVerificationProviderException {
      rethrow;
    } catch (_) {
      throw const SmsVerificationProviderException(resultUnknown: true);
    }
  }

  Map<String, dynamic> _decode(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Provider response content is intentionally not propagated or logged.
    }
    throw const SmsVerificationProviderException(resultUnknown: true);
  }

  void close() {
    if (_ownsClient) _client.close();
  }
}

/// Deterministic provider for tests and the explicitly isolated test server.
/// It is never selected by a request parameter and is not a production fallback.
class MockVerifyProvider implements SmsVerificationProvider {
  MockVerifyProvider({required this.mockSecret}) {
    if (mockSecret.length < 32) {
      throw ArgumentError.value(mockSecret.length, 'mockSecret');
    }
  }

  final String mockSecret;
  int startCount = 0;

  @override
  Future<void> startVerification({
    required String phoneE164,
    required String challengeId,
  }) async {
    startCount++;
  }

  @override
  Future<SmsVerificationCheckResult> checkVerification({
    required String phoneE164,
    required String challengeId,
    required String code,
  }) async {
    return code == codeForTesting(phoneE164, challengeId)
        ? SmsVerificationCheckResult.approved
        : SmsVerificationCheckResult.rejected;
  }

  /// Exposed for local test harnesses only; the HTTP API never returns this.
  String codeForTesting(String phoneE164, String challengeId) {
    final digest = Hmac(
      sha256,
      utf8.encode(mockSecret),
    ).convert(utf8.encode('$phoneE164:$challengeId'));
    final numeric =
        int.parse(digest.toString().substring(0, 8), radix: 16) % 1000000;
    return numeric.toString().padLeft(6, '0');
  }
}

class UnavailableSmsVerificationProvider implements SmsVerificationProvider {
  const UnavailableSmsVerificationProvider();

  @override
  Future<SmsVerificationCheckResult> checkVerification({
    required String phoneE164,
    required String challengeId,
    required String code,
  }) => throw const SmsVerificationProviderException(resultUnknown: false);

  @override
  Future<void> startVerification({
    required String phoneE164,
    required String challengeId,
  }) => throw const SmsVerificationProviderException(resultUnknown: false);
}
