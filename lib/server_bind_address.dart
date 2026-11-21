import 'dart:io';

/// Resolves the optional server bind address.
///
/// An unset value preserves the historical all-IPv4-interfaces behavior.
/// An explicit value must be an IP literal; hostnames are rejected so the
/// selected interface cannot vary with DNS configuration.
InternetAddress serverBindAddress(String? configuredAddress) {
  if (configuredAddress == null) return InternetAddress.anyIPv4;

  final address = InternetAddress.tryParse(configuredAddress);
  if (address == null) {
    throw const FormatException(
      'CITY6_BIND_ADDRESS must be an IPv4 or IPv6 address literal.',
    );
  }
  return address;
}
