import 'package:dlibphonenumber/dlibphonenumber.dart';
import 'package:gocity6_backend/auth/passenger_phone_number_parser.dart';
import 'package:test/test.dart';

void main() {
  final parser = PassengerPhoneNumberParser();
  final util = PhoneNumberUtil.instance;

  test(
    'allowlist contains exactly the 27 EU countries plus NO, IS, US, CA',
    () {
      expect(PassengerPhoneNumberParser.supportedRegions, hasLength(31));
      expect(
        PassengerPhoneNumberParser.supportedRegions,
        containsAll(['NO', 'IS', 'US', 'CA']),
      );
    },
  );

  test('metadata-valid mobile examples normalize for every allowed region', () {
    for (final region in PassengerPhoneNumberParser.supportedRegions) {
      final number =
          util.getExampleNumberForType(
            regionCode: region,
            type: PhoneNumberType.mobile,
          ) ??
          util.getExampleNumberForType(
            regionCode: region,
            type: PhoneNumberType.fixedLineOrMobile,
          );
      expect(number, isNotNull, reason: 'No metadata example for $region.');
      final formatted = util.format(number!, PhoneNumberFormat.e164);
      final result = parser.parse(formatted);
      expect(result.regionCode, region);
      expect(result.e164, formatted);
    }
  });

  test('normalizes + and 00 international forms and visual separators', () {
    final plus = parser.parse('+359 (888) 123-456');
    final internationalPrefix = parser.parse('00359 888 123 456');

    expect(plus.e164, '+359888123456');
    expect(internationalPrefix.e164, plus.e164);
    expect(plus.regionCode, 'BG');
  });

  test('requires international prefix and refuses national assumptions', () {
    expect(
      () => parser.parse('0888123456'),
      throwsA(
        isA<PassengerPhoneNumberException>().having(
          (error) => error.reason,
          'reason',
          PassengerPhoneNumberError.internationalPrefixRequired,
        ),
      ),
    );
  });

  test('rejects invalid numbers and non-mobile service types', () {
    for (final value in ['+999123456', '+359ABC123456', '+359888123456x']) {
      expect(
        () => parser.parse(value),
        throwsA(isA<PassengerPhoneNumberException>()),
      );
    }
    expect(
      () => parser.parse('+18005550100'),
      throwsA(
        isA<PassengerPhoneNumberException>().having(
          (error) => error.reason,
          'reason',
          PassengerPhoneNumberError.notSmsCapableType,
        ),
      ),
    );
  });

  test('the full NANP number distinguishes US/Canada from other regions', () {
    final us = parser.parse('+12025550123');
    final canada = parser.parse('+14165550123');
    expect(us.regionCode, 'US');
    expect(canada.regionCode, 'CA');

    final unsupportedNanpExamples = [
      util.getExampleNumber('PR'),
      util.getExampleNumber('BS'),
    ];
    expect(unsupportedNanpExamples, everyElement(isNotNull));
    for (final number in unsupportedNanpExamples) {
      final unsupported = util.format(number!, PhoneNumberFormat.e164);
      expect(
        () => parser.parse(unsupported),
        throwsA(
          isA<PassengerPhoneNumberException>().having(
            (error) => error.reason,
            'reason',
            PassengerPhoneNumberError.unsupportedRegion,
          ),
        ),
      );
    }
  });
}
