import 'package:gocity6_backend/admin_auth/argon2_admin_password_hasher.dart';
import 'package:test/test.dart';

void main() {
  test(
    'Argon2id hashes and verifies without returning the plaintext',
    () async {
      final hasher = Argon2AdminPasswordHasher();
      const password = 'synthetic-admin-password';
      final encoded = await hasher.hash(password);
      expect(encoded, startsWith(r'$argon2id$v=19$m='));
      expect(encoded, isNot(password));
      expect(await hasher.verify(password, encoded), isTrue);
      expect(await hasher.verify('different-password', encoded), isFalse);
      expect(
        await hasher.verify(
          password,
          r'$argon2id$v=19$m=4294967295,t=2,p=1$a$b',
        ),
        isFalse,
      );
      expect(
        await hasher.verify(
          password,
          r'$argon2id$v=19$m=19456,t=1,p=1$AAAAAAAAAAAAAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        ),
        isFalse,
      );
      expect(
        await hasher.verify(password, List.filled(257, 'x').join()),
        isFalse,
      );
    },
  );
}
