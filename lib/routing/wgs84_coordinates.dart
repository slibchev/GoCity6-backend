/// A complete, validated WGS84 latitude/longitude pair.
class Wgs84Coordinates {
  const Wgs84Coordinates({required this.latitude, required this.longitude});

  final double latitude;
  final double longitude;

  /// Parses an optional coordinate pair from JSON.
  ///
  /// Both absent, or both explicitly null, means no coordinates were sent.
  /// A partially supplied or invalid pair is rejected.
  static Wgs84Coordinates? parseJson(
    Map<String, dynamic> body, {
    required String latitudeKey,
    required String longitudeKey,
  }) {
    final hasLatitude = body.containsKey(latitudeKey);
    final hasLongitude = body.containsKey(longitudeKey);

    if (!hasLatitude && !hasLongitude) {
      return null;
    }
    if (hasLatitude != hasLongitude) {
      throw const InvalidWgs84CoordinatesException();
    }

    final latitudeValue = body[latitudeKey];
    final longitudeValue = body[longitudeKey];
    if (latitudeValue == null && longitudeValue == null) {
      return null;
    }
    if (latitudeValue is! num || longitudeValue is! num) {
      throw const InvalidWgs84CoordinatesException();
    }

    final latitude = latitudeValue.toDouble();
    final longitude = longitudeValue.toDouble();
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      throw const InvalidWgs84CoordinatesException();
    }

    return Wgs84Coordinates(latitude: latitude, longitude: longitude);
  }
}

class InvalidWgs84CoordinatesException implements Exception {
  const InvalidWgs84CoordinatesException();
}
