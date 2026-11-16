import 'dart:async';
import 'dart:convert';

import 'package:gocity6_backend/auth/passenger_sms_verification_provider.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

class _FakeClient extends http.BaseClient {
  _FakeClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;
  http.BaseRequest? lastRequest;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    lastRequest = request;
    return handler(request);
  }
}

http.StreamedResponse _response(int status, Map<String, Object?> body) =>
    http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(body))), status);

void main() {
  test(
    'isolated mock code is per challenge and survives provider recreation',
    () async {
      const secret = 'test-only-mock-secret-that-is-at-least-32-characters';
      const phone = '+359888123456';
      const challenge = '123e4567-e89b-42d3-a456-426614174000';
      const otherChallenge = '123e4567-e89b-42d3-a456-426614174001';
      final firstInstance = MockVerifyProvider(mockSecret: secret);
      final recreatedInstance = MockVerifyProvider(mockSecret: secret);
      final code = firstInstance.codeForTesting(phone, challenge);

      expect(
        await recreatedInstance.checkVerification(
          phoneE164: phone,
          challengeId: challenge,
          code: code,
        ),
        SmsVerificationCheckResult.approved,
      );
      expect(code, isNot(firstInstance.codeForTesting(phone, otherChallenge)));
    },
  );

  test('uses Verify V2 SMS start and verification check requests', () async {
    final responses = <http.StreamedResponse>[
      _response(201, {'status': 'pending'}),
      _response(200, {'status': 'approved'}),
    ];
    final client = _FakeClient((_) async => responses.removeAt(0));
    final provider = TwilioVerifyProvider(
      apiKeySid: 'SK_TEST',
      apiKeySecret: 'test-secret',
      verifyServiceSid: 'VA_TEST',
      client: client,
    );

    await provider.startVerification(
      phoneE164: '+359888123456',
      challengeId: 'challenge-test',
    );
    final startRequest = client.lastRequest!;
    expect(startRequest.url.path, '/v2/Services/VA_TEST/Verifications');
    expect(startRequest.headers['authorization'], startsWith('Basic '));
    expect(startRequest, isA<http.AbortableRequest>());
    final startBody = Uri.splitQueryString(
      utf8.decode(await startRequest.finalize().toBytes()),
    );
    expect(startBody, {'To': '+359888123456', 'Channel': 'sms'});

    final result = await provider.checkVerification(
      phoneE164: '+359888123456',
      challengeId: 'challenge-test',
      code: '123456',
    );
    final checkRequest = client.lastRequest!;
    expect(checkRequest.url.path, '/v2/Services/VA_TEST/VerificationCheck');
    final checkBody = Uri.splitQueryString(
      utf8.decode(await checkRequest.finalize().toBytes()),
    );
    expect(checkBody, {'To': '+359888123456', 'Code': '123456'});
    expect(result, SmsVerificationCheckResult.approved);
  });

  test('maps provider rejected and missing verification states', () async {
    final responses = <http.StreamedResponse>[
      _response(200, {'status': 'pending'}),
      _response(404, {'code': 60431}),
    ];
    final provider = TwilioVerifyProvider(
      apiKeySid: 'SK_TEST',
      apiKeySecret: 'test-secret',
      verifyServiceSid: 'VA_TEST',
      client: _FakeClient((_) async => responses.removeAt(0)),
    );
    expect(
      await provider.checkVerification(
        phoneE164: '+359888123456',
        challengeId: 'challenge-test',
        code: '000000',
      ),
      SmsVerificationCheckResult.rejected,
    );
    expect(
      await provider.checkVerification(
        phoneE164: '+359888123456',
        challengeId: 'challenge-test',
        code: '123456',
      ),
      SmsVerificationCheckResult.notFound,
    );
  });

  test('aborts a timed out request and reports an unknown result', () async {
    final requestStarted = Completer<void>();
    final client = _FakeClient((request) async {
      requestStarted.complete();
      final abortable = request as http.AbortableRequest;
      await abortable.abortTrigger;
      throw StateError('aborted');
    });
    final provider = TwilioVerifyProvider(
      apiKeySid: 'SK_TEST',
      apiKeySecret: 'test-secret',
      verifyServiceSid: 'VA_TEST',
      client: client,
      timeout: const Duration(milliseconds: 10),
    );

    await expectLater(
      provider.startVerification(
        phoneE164: '+359888123456',
        challengeId: 'challenge-timeout',
      ),
      throwsA(
        isA<SmsVerificationProviderException>().having(
          (error) => error.resultUnknown,
          'resultUnknown',
          isTrue,
        ),
      ),
    );
    expect(requestStarted.isCompleted, isTrue);
  });

  test('response body is covered by the total provider timeout', () async {
    final requestStarted = Completer<void>();
    final requestAborted = Completer<void>();
    final client = _FakeClient((request) async {
      requestStarted.complete();
      final abortable = request as http.AbortableRequest;
      abortable.abortTrigger!.then((_) => requestAborted.complete());
      return http.StreamedResponse(
        Stream<List<int>>.multi((_) {}),
        201,
        contentLength: null,
      );
    });
    final provider = TwilioVerifyProvider(
      apiKeySid: 'SK_TEST',
      apiKeySecret: 'test-secret',
      verifyServiceSid: 'VA_TEST',
      client: client,
      timeout: const Duration(milliseconds: 10),
    );

    await expectLater(
      provider.startVerification(
        phoneE164: '+359888123456',
        challengeId: 'challenge-body-timeout',
      ),
      throwsA(
        isA<SmsVerificationProviderException>().having(
          (error) => error.resultUnknown,
          'resultUnknown',
          isTrue,
        ),
      ),
    );
    expect(requestStarted.isCompleted, isTrue);
    await requestAborted.future.timeout(const Duration(seconds: 1));
  });
}
