import 'dart:async';
import 'dart:convert';

import 'package:gocity6_backend/routing/google_reverse_geocode_api.dart';
import 'package:gocity6_backend/routing/google_reverse_geocoder.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

Request _request(Object body) => Request(
  'POST',
  Uri.parse('http://localhost/places/reverse-geocode'),
  body: jsonEncode(body),
);

Future<Map<String, dynamic>> _responseJson(Response response) async =>
    jsonDecode(await response.readAsString()) as Map<String, dynamic>;

void main() {
  test(
    'returns provider address and preserves the selected coordinates',
    () async {
      Uri? requestedUri;
      final client = MockClient((request) async {
        requestedUri = request.url;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'status': 'OK',
              'results': [
                {'formatted_address': 'ул. Верила 2, София, България'},
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final api = GoogleReverseGeocodeApi(
        geocoder: GoogleReverseGeocoder(
          apiKey: 'server-test-key',
          client: client,
        ),
      );

      final response = await api.handle(
        _request({'latitude': 42.6977, 'longitude': 23.3219}),
      );

      expect(response.statusCode, 200);
      final responseBody = await response.readAsString();
      expect(jsonDecode(responseBody), {
        'latitude': 42.6977,
        'longitude': 23.3219,
        'address': 'ул. Верила 2, София, България',
        'status': 'ok',
      });
      expect(requestedUri?.queryParameters['latlng'], '42.6977,23.3219');
      expect(requestedUri?.queryParameters['key'], 'server-test-key');
      expect(responseBody, isNot(contains('server-test-key')));
      client.close();
    },
  );

  test(
    'returns a predictable null address when provider has no result',
    () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({'status': 'ZERO_RESULTS', 'results': []}),
          200,
        ),
      );
      final api = GoogleReverseGeocodeApi(
        geocoder: GoogleReverseGeocoder(apiKey: 'test-key', client: client),
      );

      final response = await api.handle(
        _request({'latitude': 42.6977, 'longitude': 23.3219}),
      );

      expect(response.statusCode, 200);
      expect(await _responseJson(response), {
        'latitude': 42.6977,
        'longitude': 23.3219,
        'address': isNull,
        'status': 'unavailable',
      });
      client.close();
    },
  );

  test(
    'returns a predictable null address on provider error and timeout',
    () async {
      final providerClient = MockClient(
        (_) async => http.Response('unavailable', 503),
      );
      final providerApi = GoogleReverseGeocodeApi(
        geocoder: GoogleReverseGeocoder(
          apiKey: 'test-key',
          client: providerClient,
        ),
      );
      final providerResponse = await providerApi.handle(
        _request({'latitude': 42.6977, 'longitude': 23.3219}),
      );
      expect(await _responseJson(providerResponse), {
        'latitude': 42.6977,
        'longitude': 23.3219,
        'address': isNull,
        'status': 'unavailable',
      });
      providerClient.close();

      final neverCompletes = Completer<http.Response>();
      final timeoutClient = MockClient((_) => neverCompletes.future);
      final timeoutApi = GoogleReverseGeocodeApi(
        geocoder: GoogleReverseGeocoder(
          apiKey: 'test-key',
          client: timeoutClient,
          timeout: const Duration(milliseconds: 5),
        ),
      );
      final timeoutResponse = await timeoutApi.handle(
        _request({'latitude': 42.6977, 'longitude': 23.3219}),
      );
      expect(await _responseJson(timeoutResponse), {
        'latitude': 42.6977,
        'longitude': 23.3219,
        'address': isNull,
        'status': 'unavailable',
      });
      neverCompletes.complete(http.Response('{}', 200));
      timeoutClient.close();
    },
  );

  test(
    'rejects incomplete and invalid coordinate pairs without a lookup',
    () async {
      var requestCount = 0;
      final client = MockClient((_) async {
        requestCount++;
        fail('Invalid coordinates must not call Google.');
      });
      final api = GoogleReverseGeocodeApi(
        geocoder: GoogleReverseGeocoder(apiKey: 'test-key', client: client),
      );

      for (final body in <Map<String, Object?>>[
        {'latitude': 42.6977},
        {'longitude': 23.3219},
        {'latitude': '42.6977', 'longitude': 23.3219},
        {'latitude': 90.1, 'longitude': 23.3219},
        {'latitude': 42.6977, 'longitude': -180.1},
        {'latitude': null, 'longitude': null},
      ]) {
        final response = await api.handle(_request(body));
        expect(response.statusCode, 400, reason: '$body');
        expect(await _responseJson(response), {
          'error': 'A complete WGS84 coordinate pair is required.',
        });
      }

      expect(requestCount, 0);
      client.close();
    },
  );
}
