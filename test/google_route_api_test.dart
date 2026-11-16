import 'dart:async';
import 'dart:convert';

import 'package:gocity6_backend/routing/google_route_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const _routeResponse = {
  'routes': [
    {
      'distanceMeters': 12500,
      'duration': '900s',
      'polyline': {'encodedPolyline': 'encoded-route'},
      'legs': [
        {
          'startLocation': {
            'latLng': {'latitude': 42.7, 'longitude': 23.3},
          },
          'endLocation': {
            'latLng': {'latitude': 42.6, 'longitude': 23.4},
          },
        },
      ],
    },
  ],
};

Request _routeRequest({
  String pickup = 'Sofia Center',
  String? destination = 'Sofia Airport',
  String? pickupPlaceId,
  String? destinationPlaceId,
  double? pickupLatitude,
  double? pickupLongitude,
  double? destinationLatitude,
  double? destinationLongitude,
}) {
  return Request(
    'POST',
    Uri.parse('http://localhost/route'),
    body: jsonEncode({
      'pickup': pickup,
      'destination': ?destination,
      'pickupPlaceId': ?pickupPlaceId,
      'destinationPlaceId': ?destinationPlaceId,
      'pickupLatitude': ?pickupLatitude,
      'pickupLongitude': ?pickupLongitude,
      'destinationLatitude': ?destinationLatitude,
      'destinationLongitude': ?destinationLongitude,
    }),
  );
}

Future<Response> _sendRoute(
  GoogleRouteApi api, {
  String pickup = 'Sofia Center',
  String? destination = 'Sofia Airport',
  String? pickupPlaceId,
  String? destinationPlaceId,
  double? pickupLatitude,
  double? pickupLongitude,
  double? destinationLatitude,
  double? destinationLongitude,
}) {
  return api.handle(
    _routeRequest(
      pickup: pickup,
      destination: destination,
      pickupPlaceId: pickupPlaceId,
      destinationPlaceId: destinationPlaceId,
      pickupLatitude: pickupLatitude,
      pickupLongitude: pickupLongitude,
      destinationLatitude: destinationLatitude,
      destinationLongitude: destinationLongitude,
    ),
  );
}

Future<Object?> _responseJson(Response response) async =>
    jsonDecode(await response.readAsString());

void main() {
  test(
    'calculates a route after geocoding and preserves the response fields',
    () async {
      final requestedUris = <Uri>[];
      final client = MockClient((request) async {
        requestedUris.add(request.url);
        if (request.url.host == 'maps.googleapis.com') {
          return http.Response(
            jsonEncode({
              'status': 'OK',
              'results': [
                {
                  'geometry': {
                    'location': {'lat': 42.7, 'lng': 23.3},
                  },
                },
              ],
            }),
            200,
          );
        }
        expect(request.url.host, 'routes.googleapis.com');
        final sentBody = jsonDecode(request.body) as Map<String, dynamic>;
        expect(sentBody['travelMode'], 'DRIVE');
        expect(sentBody['routingPreference'], 'TRAFFIC_AWARE');
        expect(sentBody['units'], 'METRIC');
        expect(
          request.headers['X-Goog-FieldMask'],
          contains('routes.polyline.encodedPolyline'),
        );
        return http.Response(jsonEncode(_routeResponse), 200);
      });
      final api = GoogleRouteApi(apiKey: 'test-key', client: client);

      final response = await _sendRoute(
        api,
        destinationPlaceId: 'destination-place',
      );

      expect(response.statusCode, 200);
      expect(response.headers['content-type'], 'application/json');
      expect(await _responseJson(response), {
        'distanceKm': 12.5,
        'durationMinutes': 15.0,
        'pickupLatitude': 42.7,
        'pickupLongitude': 23.3,
        'destinationLatitude': 42.6,
        'destinationLongitude': 23.4,
        'encodedPolyline': 'encoded-route',
      });
      expect(requestedUris, hasLength(2));
      expect(requestedUris.first.host, 'maps.googleapis.com');
      expect(requestedUris.first.queryParameters['address'], 'Sofia Center');
      expect(requestedUris.last.host, 'routes.googleapis.com');

      client.close();
    },
  );

  test(
    'uses exact pickup and destination coordinates as route waypoints',
    () async {
      final client = MockClient((request) async {
        expect(request.url.host, 'routes.googleapis.com');
        final sentBody = jsonDecode(request.body) as Map<String, dynamic>;
        expect(sentBody['origin'], {
          'location': {
            'latLng': {'latitude': 42.6977, 'longitude': 23.3219},
          },
        });
        expect(sentBody['destination'], {
          'location': {
            'latLng': {'latitude': 42.65, 'longitude': 23.38},
          },
        });
        return http.Response(jsonEncode(_routeResponse), 200);
      });
      final api = GoogleRouteApi(apiKey: 'test-key', client: client);

      final response = await _sendRoute(
        api,
        pickup: '',
        pickupLatitude: 42.6977,
        pickupLongitude: 23.3219,
        destination: null,
        destinationLatitude: 42.65,
        destinationLongitude: 23.38,
      );

      expect(response.statusCode, 200);
      expect(await _responseJson(response), {
        'distanceKm': 12.5,
        'durationMinutes': 15.0,
        'pickupLatitude': 42.7,
        'pickupLongitude': 23.3,
        'destinationLatitude': 42.6,
        'destinationLongitude': 23.4,
        'encodedPolyline': 'encoded-route',
      });
      client.close();
    },
  );

  test('uses destination coordinates while geocoding a text pickup', () async {
    final requestedHosts = <String>[];
    final client = MockClient((request) async {
      requestedHosts.add(request.url.host);
      if (request.url.host == 'maps.googleapis.com') {
        expect(request.url.queryParameters['address'], 'Sofia Center');
        return http.Response(
          jsonEncode({
            'status': 'OK',
            'results': [
              {
                'geometry': {
                  'location': {'lat': 42.7, 'lng': 23.3},
                },
              },
            ],
          }),
          200,
        );
      }

      final sentBody = jsonDecode(request.body) as Map<String, dynamic>;
      expect(sentBody['destination'], {
        'location': {
          'latLng': {'latitude': 42.65, 'longitude': 23.38},
        },
      });
      return http.Response(jsonEncode(_routeResponse), 200);
    });
    final api = GoogleRouteApi(apiKey: 'test-key', client: client);

    final response = await _sendRoute(
      api,
      destinationLatitude: 42.65,
      destinationLongitude: 23.38,
    );

    expect(response.statusCode, 200);
    expect(requestedHosts, ['maps.googleapis.com', 'routes.googleapis.com']);
    client.close();
  });

  test('keeps the legacy text-address route behavior', () async {
    final geocodedAddresses = <String>[];
    final client = MockClient((request) async {
      if (request.url.host == 'maps.googleapis.com') {
        final address = request.url.queryParameters['address']!;
        geocodedAddresses.add(address);
        final isPickup = address == 'Sofia Center';
        return http.Response(
          jsonEncode({
            'status': 'OK',
            'results': [
              {
                'geometry': {
                  'location': {
                    'lat': isPickup ? 42.7 : 42.6,
                    'lng': isPickup ? 23.3 : 23.4,
                  },
                },
              },
            ],
          }),
          200,
        );
      }

      final sentBody = jsonDecode(request.body) as Map<String, dynamic>;
      expect(sentBody['origin']['location']['latLng']['latitude'], 42.7);
      expect(sentBody['destination']['location']['latLng']['latitude'], 42.6);
      return http.Response(jsonEncode(_routeResponse), 200);
    });
    final api = GoogleRouteApi(apiKey: 'test-key', client: client);

    final response = await _sendRoute(api);

    expect(response.statusCode, 200);
    expect(geocodedAddresses, ['Sofia Center', 'Sofia Airport']);
    client.close();
  });

  test(
    'rejects incomplete, nonnumeric, or out-of-range coordinate pairs',
    () async {
      var requestCount = 0;
      final client = MockClient((_) async {
        requestCount++;
        fail('Invalid coordinate pairs must not call Google.');
      });
      final api = GoogleRouteApi(apiKey: 'test-key', client: client);
      final base = {'pickup': 'Sofia Center', 'destination': 'Sofia Airport'};
      final invalidFields = <Map<String, Object?>>[
        {'destinationLatitude': 42.65},
        {'destinationLongitude': 23.38},
        {'destinationLatitude': '42.65', 'destinationLongitude': 23.38},
        {'destinationLatitude': 90.1, 'destinationLongitude': 23.38},
        {'destinationLatitude': 42.65, 'destinationLongitude': 180.1},
        {'pickupLatitude': 42.7},
        {'pickupLatitude': 42.7, 'pickupLongitude': -180.1},
      ];

      for (final fields in invalidFields) {
        final response = await api.handle(
          Request(
            'POST',
            Uri.parse('http://localhost/route'),
            body: jsonEncode({...base, ...fields}),
          ),
        );
        expect(response.statusCode, 400, reason: '$fields');
        expect(await _responseJson(response), {
          'error': 'Coordinates must be supplied as a valid WGS84 pair.',
        });
      }
      expect(requestCount, 0);
      client.close();
    },
  );

  test('returns 504 and aborts a timed out geocoding request', () async {
    final abortObserved = Completer<void>();
    final client = MockClient.streaming((request, _) async {
      expect(request.url.host, 'maps.googleapis.com');
      final abortable = request as http.Abortable;
      await abortable.abortTrigger!;
      abortObserved.complete();
      throw http.RequestAbortedException(request.url);
    });
    final api = GoogleRouteApi(
      apiKey: 'test-key',
      client: client,
      timeout: const Duration(milliseconds: 30),
    );

    final response = await _sendRoute(api, destinationPlaceId: 'destination');

    expect(response.statusCode, 504);
    expect(await _responseJson(response), {
      'error': 'Route calculation timed out.',
    });
    await abortObserved.future.timeout(const Duration(seconds: 1));

    client.close();
  });

  test('returns 504 and aborts a timed out Google Routes request', () async {
    final abortObserved = Completer<void>();
    final client = MockClient.streaming((request, _) async {
      expect(request.url.host, 'routes.googleapis.com');
      final abortable = request as http.Abortable;
      await abortable.abortTrigger!;
      abortObserved.complete();
      throw http.RequestAbortedException(request.url);
    });
    final api = GoogleRouteApi(
      apiKey: 'test-key',
      client: client,
      timeout: const Duration(milliseconds: 30),
    );

    final response = await _sendRoute(
      api,
      pickupLatitude: 42.7,
      pickupLongitude: 23.3,
      destinationPlaceId: 'destination',
    );

    expect(response.statusCode, 504);
    expect(await _responseJson(response), {
      'error': 'Route calculation timed out.',
    });
    await abortObserved.future.timeout(const Duration(seconds: 1));

    client.close();
  });

  test('keeps provider errors as controlled 500 responses', () async {
    final geocodingClient = MockClient(
      (_) async => http.Response('unavailable', 503),
    );
    final geocodingApi = GoogleRouteApi(
      apiKey: 'test-key',
      client: geocodingClient,
    );

    final geocodingResponse = await _sendRoute(
      geocodingApi,
      destinationPlaceId: 'destination',
    );

    expect(geocodingResponse.statusCode, 500);
    expect(await _responseJson(geocodingResponse), {
      'error': 'Route calculation failed.',
    });
    geocodingClient.close();

    final routesClient = MockClient(
      (_) async => http.Response('unavailable', 503),
    );
    final routesApi = GoogleRouteApi(apiKey: 'test-key', client: routesClient);

    final routesResponse = await _sendRoute(
      routesApi,
      pickupLatitude: 42.7,
      pickupLongitude: 23.3,
      destinationPlaceId: 'destination',
    );

    expect(routesResponse.statusCode, 500);
    expect(await _responseJson(routesResponse), {
      'error': 'Route calculation failed.',
    });
    routesClient.close();
  });

  test('route validation keeps the existing 400 response', () async {
    final client = MockClient((_) async {
      fail('Invalid requests must not call Google.');
    });
    final api = GoogleRouteApi(apiKey: 'test-key', client: client);

    final response = await api.handle(
      Request('POST', Uri.parse('http://localhost/route'), body: '{}'),
    );

    expect(response.statusCode, 400);
    expect(await _responseJson(response), {
      'error': 'Pickup and destination are required.',
    });
    client.close();
  });
}
