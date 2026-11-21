import 'dart:io';

import 'package:gocity6_backend/server_bind_address.dart';
import 'package:test/test.dart';

void main() {
  group('serverBindAddress', () {
    test('keeps the historical all-IPv4 default when unset', () {
      final address = serverBindAddress(null);

      expect(address.type, InternetAddressType.IPv4);
      expect(address.address, '0.0.0.0');
    });

    test('accepts an explicit loopback address', () {
      final address = serverBindAddress('127.0.0.1');

      expect(address.type, InternetAddressType.IPv4);
      expect(address.address, '127.0.0.1');
    });

    test('accepts an explicit IPv6 loopback address', () {
      final address = serverBindAddress('::1');

      expect(address.type, InternetAddressType.IPv6);
      expect(address.address, '::1');
    });

    test('rejects an invalid explicit value instead of falling back', () {
      expect(() => serverBindAddress('localhost'), throwsFormatException);
      expect(() => serverBindAddress(''), throwsFormatException);
    });
  });
}
