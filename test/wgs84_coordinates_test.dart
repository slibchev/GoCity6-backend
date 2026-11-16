import 'package:gocity6_backend/routing/wgs84_coordinates.dart';
import 'package:test/test.dart';

void main() {
  test('parses valid WGS84 bounds', () {
    final coordinates = Wgs84Coordinates.parseJson(
      {'lat': -90, 'lng': 180},
      latitudeKey: 'lat',
      longitudeKey: 'lng',
    );

    expect(coordinates?.latitude, -90);
    expect(coordinates?.longitude, 180);
  });

  test('rejects non-finite and out-of-range values', () {
    for (final body in <Map<String, Object>>[
      {'lat': double.nan, 'lng': 23.3},
      {'lat': double.infinity, 'lng': 23.3},
      {'lat': 42.7, 'lng': double.negativeInfinity},
      {'lat': 90.01, 'lng': 23.3},
      {'lat': 42.7, 'lng': 180.01},
    ]) {
      expect(
        () => Wgs84Coordinates.parseJson(
          body,
          latitudeKey: 'lat',
          longitudeKey: 'lng',
        ),
        throwsA(isA<InvalidWgs84CoordinatesException>()),
        reason: '$body',
      );
    }
  });

  test('rejects partial coordinate pairs and allows omitted pairs', () {
    Wgs84Coordinates? parse(Map<String, Object?> body) =>
        Wgs84Coordinates.parseJson(
          body,
          latitudeKey: 'lat',
          longitudeKey: 'lng',
        );

    expect(parse({}), isNull);
    expect(
      () => parse({'lat': 42.7}),
      throwsA(isA<InvalidWgs84CoordinatesException>()),
    );
    expect(
      () => parse({'lng': 23.3}),
      throwsA(isA<InvalidWgs84CoordinatesException>()),
    );
    expect(
      () => parse({'lat': 42.7, 'lng': null}),
      throwsA(isA<InvalidWgs84CoordinatesException>()),
    );
  });
}
