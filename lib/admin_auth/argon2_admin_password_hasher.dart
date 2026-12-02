import 'dart:convert';
import 'dart:async';
import 'dart:isolate';

import 'package:serverpod_argon2/serverpod_argon2.dart';

abstract interface class AdminPasswordHasher {
  Future<String> hash(String password);

  Future<bool> verify(String password, String encodedHash);
}

/// Argon2id hasher with OWASP parameters from the pinned package defaults.
///
/// Work is serialized and moved off the HTTP isolate. This bounds concurrent
/// Argon2 memory use without rejecting or rate-limiting login attempts.
final class Argon2AdminPasswordHasher implements AdminPasswordHasher {
  Future<void> _tail = Future<void>.value();

  @override
  Future<String> hash(String password) => _enqueue(
    () => Isolate.run(() async {
      final argon2 = await Argon2.load();
      return argon2.hash(password, parameters: Argon2Parameters.owasp);
    }),
  );

  @override
  Future<bool> verify(String password, String encodedHash) {
    if (!_isSupportedHash(encodedHash)) return Future<bool>.value(false);
    return _enqueue(
      () => Isolate.run(() async {
        final argon2 = await Argon2.load();
        try {
          return argon2.verify(password, encodedHash);
        } on FormatException {
          return false;
        } on Argon2Exception {
          return false;
        }
      }),
    );
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        result.complete(await operation());
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    });
    return result.future;
  }

  bool _isSupportedHash(String value) {
    if (value.length > 256) return false;
    final match = RegExp(
      r'^\$argon2id\$v=19\$m=(\d+),t=(\d+),p=(\d+)\$([A-Za-z0-9+/]+)\$([A-Za-z0-9+/]+)$',
    ).firstMatch(value);
    if (match == null) return false;

    final memoryKiB = int.tryParse(match.group(1)!);
    final iterations = int.tryParse(match.group(2)!);
    final parallelism = int.tryParse(match.group(3)!);
    final salt = _decodePhcBase64(match.group(4)!);
    final hash = _decodePhcBase64(match.group(5)!);
    return memoryKiB != null &&
        iterations != null &&
        parallelism != null &&
        memoryKiB >= 19 * 1024 &&
        memoryKiB <= 64 * 1024 &&
        iterations >= 2 &&
        iterations <= 5 &&
        parallelism >= 1 &&
        parallelism <= 4 &&
        salt?.length == 16 &&
        hash?.length == 32;
  }

  List<int>? _decodePhcBase64(String value) {
    try {
      return base64.decode(base64.normalize(value));
    } on FormatException {
      return null;
    }
  }
}
