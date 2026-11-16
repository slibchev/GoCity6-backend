import 'dart:convert';

import 'package:shelf/shelf.dart';

import 'google_reverse_geocoder.dart';
import 'wgs84_coordinates.dart';

/// Passenger-facing HTTP wrapper around the server-side Google geocoder.
class GoogleReverseGeocodeApi {
  const GoogleReverseGeocodeApi({required this.geocoder});

  final GoogleReverseGeocoder geocoder;

  Future<Response> handle(Request request) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(await request.readAsString());
    } on FormatException {
      return _badRequest('A JSON body is required.');
    }

    if (decoded is! Map<String, dynamic>) {
      return _badRequest('A JSON object is required.');
    }

    final Wgs84Coordinates coordinates;
    try {
      final parsed = Wgs84Coordinates.parseJson(
        decoded,
        latitudeKey: 'latitude',
        longitudeKey: 'longitude',
      );
      if (parsed == null) {
        return _badRequest('A complete WGS84 coordinate pair is required.');
      }
      coordinates = parsed;
    } on InvalidWgs84CoordinatesException {
      return _badRequest('A complete WGS84 coordinate pair is required.');
    }

    String? address;
    try {
      address = await geocoder.resolve(
        latitude: coordinates.latitude,
        longitude: coordinates.longitude,
      );
    } catch (_) {
      // A reverse lookup is optional; preserve the selected coordinates.
    }

    return Response.ok(
      jsonEncode({
        'latitude': coordinates.latitude,
        'longitude': coordinates.longitude,
        'address': address,
        'status': address == null ? 'unavailable' : 'ok',
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Response _badRequest(String message) => Response(
    400,
    body: jsonEncode({'error': message}),
    headers: {'Content-Type': 'application/json'},
  );
}
