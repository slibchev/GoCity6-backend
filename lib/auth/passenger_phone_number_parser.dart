import 'package:dlibphonenumber/dlibphonenumber.dart';

enum PassengerPhoneNumberError {
  internationalPrefixRequired,
  invalidFormat,
  invalidNumber,
  unsupportedRegion,
  notSmsCapableType,
}

class PassengerPhoneNumberException implements Exception {
  const PassengerPhoneNumberException(this.reason);

  final PassengerPhoneNumberError reason;

  @override
  String toString() => 'PassengerPhoneNumberException($reason)';
}

class ParsedPassengerPhoneNumber {
  const ParsedPassengerPhoneNumber({
    required this.e164,
    required this.regionCode,
    required this.numberType,
  });

  final String e164;
  final String regionCode;
  final PhoneNumberType numberType;
}

/// Parses only explicitly international numbers. No device, IP, or default
/// country is used to infer a missing calling code.
class PassengerPhoneNumberParser {
  PassengerPhoneNumberParser({PhoneNumberUtil? phoneUtil})
    : _phoneUtil = phoneUtil ?? PhoneNumberUtil.instance;

  static const supportedRegions = <String>{
    'AT',
    'BE',
    'BG',
    'HR',
    'CY',
    'CZ',
    'DK',
    'EE',
    'FI',
    'FR',
    'DE',
    'GR',
    'HU',
    'IE',
    'IT',
    'LV',
    'LT',
    'LU',
    'MT',
    'NL',
    'PL',
    'PT',
    'RO',
    'SK',
    'SI',
    'ES',
    'SE',
    'NO',
    'IS',
    'US',
    'CA',
  };

  final PhoneNumberUtil _phoneUtil;

  ParsedPassengerPhoneNumber parse(String input) {
    var value = input.trim();
    if (value.isEmpty) {
      throw const PassengerPhoneNumberException(
        PassengerPhoneNumberError.invalidFormat,
      );
    }

    if (value.startsWith('00')) {
      value = '+${value.substring(2)}';
    } else if (!value.startsWith('+')) {
      throw const PassengerPhoneNumberException(
        PassengerPhoneNumberError.internationalPrefixRequired,
      );
    }

    // Accept common visual separators, but reject extensions, letters, and
    // punctuation that libphonenumber may otherwise normalize leniently.
    if (!RegExp(r'^\+[0-9\s().-]+$').hasMatch(value)) {
      throw const PassengerPhoneNumberException(
        PassengerPhoneNumberError.invalidFormat,
      );
    }
    final compact = value.replaceAll(RegExp(r'[\s().-]'), '');
    if (!RegExp(r'^\+[1-9][0-9]{1,14}$').hasMatch(compact)) {
      throw const PassengerPhoneNumberException(
        PassengerPhoneNumberError.invalidFormat,
      );
    }

    late final PhoneNumber parsed;
    try {
      parsed = _phoneUtil.parse(compact, null);
    } on NumberParseException {
      throw const PassengerPhoneNumberException(
        PassengerPhoneNumberError.invalidNumber,
      );
    }
    if (!_phoneUtil.isValidNumber(parsed)) {
      throw const PassengerPhoneNumberException(
        PassengerPhoneNumberError.invalidNumber,
      );
    }

    final region = _phoneUtil.getRegionCodeForNumber(parsed);
    if (region == null || !supportedRegions.contains(region)) {
      throw const PassengerPhoneNumberException(
        PassengerPhoneNumberError.unsupportedRegion,
      );
    }

    final type = _phoneUtil.getNumberType(parsed);
    // Some national plans (notably NANP) cannot distinguish fixed from mobile
    // using numbering metadata. Those are mobile-capable for Verify delivery.
    if (type != PhoneNumberType.mobile &&
        type != PhoneNumberType.fixedLineOrMobile) {
      throw const PassengerPhoneNumberException(
        PassengerPhoneNumberError.notSmsCapableType,
      );
    }

    return ParsedPassengerPhoneNumber(
      e164: _phoneUtil.format(parsed, PhoneNumberFormat.e164),
      regionCode: region,
      numberType: type,
    );
  }
}
