import 'dart:io';

import 'package:gocity6_backend/admin_auth/admin_auth_models.dart';
import 'package:gocity6_backend/admin_auth/admin_provisioning_service.dart';
import 'package:gocity6_backend/admin_auth/argon2_admin_password_hasher.dart';
import 'package:gocity6_backend/admin_auth/postgres_admin_auth_repository.dart';
import 'package:postgres/postgres.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty ||
      !const {'bootstrap', 'recover', 'revoke'}.contains(arguments.first) ||
      (arguments.first == 'revoke' && arguments.length != 2) ||
      (arguments.first != 'revoke' && arguments.length != 1)) {
    stderr.writeln(
      'Usage: dart run bin/admin_auth_maintenance.dart '
      '<bootstrap|recover|revoke SESSION_UUID>',
    );
    exitCode = 64;
    return;
  }
  if (!stdin.hasTerminal || !stdout.hasTerminal) {
    stderr.writeln('Admin maintenance requires an interactive local terminal.');
    exitCode = 1;
    return;
  }

  final environment = Platform.environment;
  final host = environment['CITY6_ADMIN_DB_HOST'];
  final port = int.tryParse(environment['CITY6_ADMIN_DB_PORT'] ?? '');
  final databaseName = environment['CITY6_ADMIN_DB_NAME'];
  final username = environment['CITY6_ADMIN_DB_USER'];
  final password = environment['CITY6_ADMIN_DB_PASSWORD'];
  final address = host == null ? null : InternetAddress.tryParse(host);
  if (host == null ||
      address == null ||
      !address.isLoopback ||
      port == null ||
      port < 1 ||
      port > 65535 ||
      databaseName == null ||
      databaseName.isEmpty ||
      username == null ||
      username.isEmpty ||
      password == null ||
      password.isEmpty) {
    stderr.writeln(
      'Explicit loopback Admin database settings are required; no defaults used.',
    );
    exitCode = 1;
    return;
  }

  Pool? database;
  try {
    database = Pool.withEndpoints([
      Endpoint(
        host: host,
        port: port,
        database: databaseName,
        username: username,
        password: password,
      ),
    ], settings: PoolSettings(sslMode: SslMode.disable, maxConnectionCount: 1));
    final identityRows = await database.execute(
      'SELECT current_database(), current_user, host(inet_server_addr()), '
      'inet_server_port()',
    );
    if (identityRows.length != 1 ||
        identityRows.single[0] != databaseName ||
        identityRows.single[1] != username ||
        identityRows.single[3] != port ||
        !const {'127.0.0.1', '::1'}.contains(identityRows.single[2])) {
      stderr.writeln(
        'Connected database identity did not match explicit settings.',
      );
      exitCode = 1;
      return;
    }

    final targetConfirmation =
        'CONFIRM ${identityRows.single[0]}@${identityRows.single[2]}:$port';
    stdout.writeln(
      'Target: ${identityRows.single[0]}@${identityRows.single[2]}:$port '
      'as ${identityRows.single[1]}.',
    );
    stdout.write('Type "$targetConfirmation" to continue: ');
    if (stdin.readLineSync() != targetConfirmation) {
      stdout.writeln('Cancelled.');
      return;
    }

    final repository = PostgresAdminAuthRepository(database: database);
    if (!await repository.isSchemaReady()) {
      stderr.writeln('Admin auth schema is unavailable; no changes were made.');
      exitCode = 1;
      return;
    }
    final passwordHasher = Argon2AdminPasswordHasher();
    final service = AdminProvisioningService(
      repository: repository,
      passwordHasher: passwordHasher,
    );
    switch (arguments.first) {
      case 'bootstrap':
        stdout.write('Admin username: ');
        final adminUsername = stdin.readLineSync();
        if (adminUsername == null || adminUsername.trim().isEmpty) {
          stdout.writeln('Invalid username.');
          exitCode = 1;
          return;
        }
        final firstPassword = _readHidden('New Admin password: ');
        final confirmation = _readHidden('Confirm Admin password: ');
        if (firstPassword == null || confirmation == null) {
          stdout.writeln('Password input unavailable.');
          exitCode = 1;
          return;
        }
        final created = await service.bootstrap(
          username: adminUsername,
          password: firstPassword,
          passwordConfirmation: confirmation,
        );
        stdout.writeln(
          created
              ? 'Admin account created.'
              : 'Admin account already exists or username conflicts.',
        );
        break;
      case 'recover':
        final firstPassword = _readHidden('New Admin password: ');
        final confirmation = _readHidden('Confirm Admin password: ');
        if (firstPassword == null || confirmation == null) {
          stdout.writeln('Password input unavailable.');
          exitCode = 1;
          return;
        }
        final recovered = await service.recoverPassword(
          password: firstPassword,
          passwordConfirmation: confirmation,
        );
        stdout.writeln(
          recovered
              ? 'Admin password recovered; all active Admin sessions revoked.'
              : 'No Admin account exists.',
        );
        break;
      case 'revoke':
        final revoked = await service.revokeCompromisedSession(
          sessionId: arguments[1],
          reason: 'administrative',
        );
        stdout.writeln(
          revoked
              ? 'Admin session revoked.'
              : 'Active Admin session not found.',
        );
        break;
    }
  } on AdminCredentialValidationException catch (error) {
    stderr.writeln('Admin credential validation failed (${error.code}).');
    exitCode = 1;
  } on Object {
    // Exceptions can contain SQL values; keep maintenance output redacted.
    stderr.writeln(
      'Admin maintenance operation failed; details were redacted.',
    );
    exitCode = 1;
  } finally {
    await database?.close();
  }
}

String? _readHidden(String prompt) {
  final previousEcho = stdin.echoMode;
  try {
    stdout.write(prompt);
    stdin.echoMode = false;
    final value = stdin.readLineSync();
    stdout.writeln();
    return value;
  } on Object {
    return null;
  } finally {
    try {
      stdin.echoMode = previousEcho;
    } on Object {
      // The process is about to leave the interactive operation.
    }
  }
}
