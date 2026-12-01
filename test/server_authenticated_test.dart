import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bcrypt/bcrypt.dart';
import 'package:crypto/crypto.dart';
import 'package:gocity6_backend/auth/passenger_sms_verification_provider.dart';
import 'package:http/http.dart' as http;
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import 'package:gocity6_backend/auth/driver_token_service.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_shift_repository.dart';
import 'package:gocity6_backend/ride/postgres_ride_request_repository.dart';
import 'package:gocity6_backend/ride/ride_request.dart';

void main() {
  const port = '8082';
  const host = 'http://127.0.0.1:$port';
  const jwtSecret = 'city6-http-integration-test-only-secret';
  const passengerRefreshSecret =
      'city6-http-integration-refresh-secret-only-32';
  final configuredDbPort = int.tryParse(
    Platform.environment['CITY6_TEST_DB_PORT'] ?? '',
  );
  final configuredDbPassword = Platform.environment['CITY6_TEST_DB_PASSWORD'];
  if (configuredDbPort != 5433 ||
      configuredDbPassword == null ||
      configuredDbPassword.isEmpty) {
    test(
      'authenticated HTTP integration tests require isolated PostgreSQL port 5433',
      () {},
      skip: 'Set CITY6_TEST_DB_PORT=5433 and test-only credentials.',
    );
    return;
  }
  final configuredDbUser =
      Platform.environment['CITY6_TEST_DB_USER'] ?? 'city6_test_runner';
  final smsRateSecret = '${const Uuid().v4()}${const Uuid().v4()}';
  final smsMockSecret = '${const Uuid().v4()}${const Uuid().v4()}';

  late Connection db;
  late String testDbPassword;
  Process? serverProcess;
  final driverId = const Uuid().v4();
  final vehicleId = const Uuid().v4();
  final shiftId = const Uuid().v4();
  final username = 'http-test-$driverId';
  final passengerOneId = const Uuid().v4();
  final passengerTwoId = const Uuid().v4();
  final passengerRideOneId = const Uuid().v4();
  final passengerRideTwoId = const Uuid().v4();
  final passengerOneUsername = 'http-passenger-$passengerOneId';
  final passengerTwoUsername = 'http-passenger-$passengerTwoId';
  const passengerOnePassword = 'test-passenger-one-password';
  const passengerTwoPassword = 'test-passenger-two-password';

  Future<void> startTestServer() async {
    final process = await Process.start(
      'dart',
      ['run', 'bin/server.dart'],
      environment: {
        'PORT': port,
        'GOOGLE_MAPS_API_KEY': 'test-api-key',
        'CITY6_RIDE_STORAGE': 'postgres',
        'CITY6_DB_NAME': 'city6_test',
        'CITY6_DB_PORT': '5433',
        'CITY6_DB_USER': configuredDbUser,
        'CITY6_DB_PASSWORD': testDbPassword,
        'CITY6_DRIVER_JWT_SECRET': jwtSecret,
        'CITY6_PASSENGER_REFRESH_SECRET': passengerRefreshSecret,
        'CITY6_SMS_PROVIDER': 'mock',
        'CITY6_PHONE_RATE_LIMIT_SECRET': smsRateSecret,
        'CITY6_TEST_SMS_MOCK_SECRET': smsMockSecret,
      },
    );
    serverProcess = process;
    await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((line) => line.contains('Server listening on port'))
        .timeout(const Duration(seconds: 30));
  }

  Future<void> restartTestServer() async {
    final process = serverProcess;
    if (process != null) {
      process.kill();
      await process.exitCode;
    }
    await startTestServer();
  }

  setUpAll(() async {
    testDbPassword = configuredDbPassword;

    db = await Connection.open(
      Endpoint(
        host: '127.0.0.1',
        port: 5433,
        database: 'city6_test',
        username: configuredDbUser,
        password: testDbPassword,
      ),
      settings: const ConnectionSettings(sslMode: SslMode.disable),
    );

    final result = await db.execute(
      'SELECT current_database(), current_user, current_schema(), '
      'host(inet_server_addr()), inet_server_port()',
    );

    expect(result.single[0], 'city6_test');
    expect(result.single[1], configuredDbUser);
    expect(result.single[2], 'public');
    expect(['127.0.0.1', '::1'], contains(result.single[3]));
    expect(result.single[4], 5433);

    final now = DateTime.now().toUtc();

    await db.execute(
      Sql.named('''
        INSERT INTO passengers (id, username, password_hash, status)
        VALUES
          (@passengerOneId, @passengerOneUsername, @passengerOneHash, 'active'),
          (@passengerTwoId, @passengerTwoUsername, @passengerTwoHash, 'active')
      '''),
      parameters: {
        'passengerOneId': passengerOneId,
        'passengerOneUsername': passengerOneUsername,
        'passengerOneHash': BCrypt.hashpw(
          passengerOnePassword,
          BCrypt.gensalt(),
        ),
        'passengerTwoId': passengerTwoId,
        'passengerTwoUsername': passengerTwoUsername,
        'passengerTwoHash': BCrypt.hashpw(
          passengerTwoPassword,
          BCrypt.gensalt(),
        ),
      },
    );

    await db.execute(
      Sql.named('''
        INSERT INTO drivers (
          id, username, password_hash,
          first_name, last_name, phone, created_at
        )
        VALUES (
          @id, @username, 'test',
          'HTTP', 'Test Driver', '000', @now
        )
      '''),
      parameters: {'id': driverId, 'username': username, 'now': now},
    );

    await db.execute(
      Sql.named('''
        INSERT INTO vehicles (
          id, plate_number, created_at
        )
        VALUES (@id, @plate, @now)
      '''),
      parameters: {'id': vehicleId, 'plate': 'TEST-$vehicleId', 'now': now},
    );

    final shiftRepository = PostgresDriverShiftRepository(database: db);

    await shiftRepository.startShift(
      shiftId: shiftId,
      driverId: driverId,
      vehicleId: vehicleId,
      startedAt: now,
    );

    final rideRepository = PostgresRideRequestRepository(database: db);
    await rideRepository.save(
      RideRequest(
        id: passengerRideOneId,
        passengerId: passengerOneId,
        pickup: 'Passenger ownership fixture pickup',
        destination: 'Passenger ownership fixture destination',
        passengers: 1,
        requestedAt: now,
      ),
    );
    await rideRepository.save(
      RideRequest(
        id: passengerRideTwoId,
        passengerId: passengerTwoId,
        pickup: 'Passenger ownership fixture pickup',
        destination: 'Passenger ownership fixture destination',
        passengers: 1,
        requestedAt: now,
      ),
    );

    await startTestServer();
  });

  tearDownAll(() async {
    try {
      final process = serverProcess;

      if (process != null) {
        process.kill();
        await process.exitCode;
      }

      await db.execute(
        Sql.named('''
          DELETE FROM driver_offer_action_outbox
          WHERE ride_id IN (@rideOne, @rideTwo)
        '''),
        parameters: {
          'rideOne': passengerRideOneId,
          'rideTwo': passengerRideTwoId,
        },
      );

      await db.execute(
        Sql.named('DELETE FROM rides WHERE id IN (@rideOne, @rideTwo)'),
        parameters: {
          'rideOne': passengerRideOneId,
          'rideTwo': passengerRideTwoId,
        },
      );

      await db.execute(
        Sql.named('''
          DELETE FROM passenger_activity_events
          WHERE passenger_id IN (@passengerOne, @passengerTwo)
        '''),
        parameters: {
          'passengerOne': passengerOneId,
          'passengerTwo': passengerTwoId,
        },
      );
      await db.execute(
        Sql.named('''
          DELETE FROM passenger_lifecycle_events
          WHERE passenger_id IN (@passengerOne, @passengerTwo)
        '''),
        parameters: {
          'passengerOne': passengerOneId,
          'passengerTwo': passengerTwoId,
        },
      );
      await db.execute(
        Sql.named('''
          DELETE FROM passenger_refresh_token_history
          WHERE session_id IN (
            SELECT session_id FROM passenger_sessions
            WHERE passenger_id IN (@passengerOne, @passengerTwo)
          )
        '''),
        parameters: {
          'passengerOne': passengerOneId,
          'passengerTwo': passengerTwoId,
        },
      );
      await db.execute(
        Sql.named('''
          DELETE FROM passenger_sessions
          WHERE passenger_id IN (@passengerOne, @passengerTwo)
        '''),
        parameters: {
          'passengerOne': passengerOneId,
          'passengerTwo': passengerTwoId,
        },
      );

      await db.execute(
        Sql.named('''
          DELETE FROM passengers
          WHERE id IN (@passengerOne, @passengerTwo)
        '''),
        parameters: {
          'passengerOne': passengerOneId,
          'passengerTwo': passengerTwoId,
        },
      );

      final passengerResidue = await db.execute(
        Sql.named('''
          SELECT
            (SELECT count(*) FROM passengers
             WHERE id IN (@passengerOne, @passengerTwo))
            +
            (SELECT count(*) FROM rides
             WHERE id IN (@rideOne, @rideTwo))
        '''),
        parameters: {
          'passengerOne': passengerOneId,
          'passengerTwo': passengerTwoId,
          'rideOne': passengerRideOneId,
          'rideTwo': passengerRideTwoId,
        },
      );
      expect(
        passengerResidue.single[0],
        0,
        reason: 'Passenger fixtures remained.',
      );

      await db.execute(
        Sql.named('''
          DELETE FROM driver_queue_states
          WHERE shift_id = @shiftId
        '''),
        parameters: {'shiftId': shiftId},
      );

      await db.execute(
        Sql.named('''
          DELETE FROM driver_shifts
          WHERE id = @shiftId
        '''),
        parameters: {'shiftId': shiftId},
      );

      await db.execute(
        Sql.named('''
          DELETE FROM vehicles
          WHERE id = @vehicleId
        '''),
        parameters: {'vehicleId': vehicleId},
      );

      await db.execute(
        Sql.named('''
          DELETE FROM driver_dispatch_states
          WHERE driver_id = @driverId
        '''),
        parameters: {'driverId': driverId},
      );

      await db.execute(
        Sql.named('''
          DELETE FROM drivers
          WHERE id = @driverId
        '''),
        parameters: {'driverId': driverId},
      );
    } finally {
      await db.close();
    }
  });

  test('concurrent HTTP ride submissions are idempotent', () async {
    final clientId = const Uuid().v4();
    final url = Uri.parse('$host/rides');
    final headers = {'Content-Type': 'application/json'};

    final payload = {
      'clientRequestId': clientId,
      'pickup': 'Test Sofia Center',
      'destination': 'Test Sofia Airport',
      'passengers': 2,
      'hasLuggage': false,
    };

    try {
      final responses = await Future.wait([
        http.post(url, headers: headers, body: jsonEncode(payload)),
        http.post(url, headers: headers, body: jsonEncode(payload)),
      ]);

      for (final response in responses) {
        expect(response.statusCode, 201, reason: response.body);
      }

      final first = jsonDecode(responses[0].body) as Map<String, dynamic>;
      final second = jsonDecode(responses[1].body) as Map<String, dynamic>;

      expect(first['id'], isA<String>());
      expect(second['id'], first['id']);

      final count = await db.execute(
        Sql.named('''
          SELECT COUNT(*) FROM rides
          WHERE client_request_id = @clientId
        '''),
        parameters: {'clientId': clientId},
      );

      expect(count.single[0], 1);

      final conflict = await http.post(
        url,
        headers: headers,
        body: jsonEncode({...payload, 'destination': 'Different destination'}),
      );

      expect(conflict.statusCode, 409, reason: conflict.body);
    } finally {
      await db.execute(
        Sql.named('''
          DELETE FROM driver_offer_action_outbox
          WHERE ride_id IN (
            SELECT id FROM rides WHERE client_request_id = @clientId
          )
        '''),
        parameters: {'clientId': clientId},
      );
      await db.execute(
        Sql.named('''
          DELETE FROM rides
          WHERE client_request_id = @clientId
        '''),
        parameters: {'clientId': clientId},
      );
    }
  });
  test('waiting rides API requires valid driver JWT', () async {
    final url = Uri.parse('$host/driver/rides/waiting');
    final waitingRideId = const Uuid().v4();
    await db.execute(
      Sql.named('''
        INSERT INTO rides (
          id, pickup, destination, passengers, requested_at, status
        ) VALUES (
          @id, 'Waiting API pickup', 'Waiting API destination',
          1, @now, 'waitingForVehicle'
        )
      '''),
      parameters: {'id': waitingRideId, 'now': DateTime.now().toUtc()},
    );

    try {
      // Заявка без JWT трябва да бъде отказана.
      final unauthorizedResponse = await http.get(url);

      expect(unauthorizedResponse.statusCode, 401);

      // Генерираме валиден JWT за тестовия шофьор.
      final tokenService = DriverTokenService(secret: jwtSecret);

      final token = tokenService.createToken(
        driverId: driverId,
        username: username,
      );

      // Заявка с валиден JWT и активна смяна.
      final response = await http.get(
        url,
        headers: {'Authorization': 'Bearer $token'},
      );

      expect(response.statusCode, 200, reason: response.body);

      final body = jsonDecode(response.body) as Map<String, dynamic>;

      expect(body['rides'], isA<List<dynamic>>());
      final rides = body['rides'] as List<dynamic>;
      final waitingRide = rides.cast<Map<String, dynamic>>().singleWhere(
        (ride) => ride['id'] == waitingRideId,
      );
      expect(waitingRide['canSelect'], isTrue);
      expect(waitingRide['combinedEtaSeconds'], isNull);
      expect(waitingRide['reasonCode'], isNull);
      expect(response.headers['cache-control'], 'no-store');
    } finally {
      await db.execute(
        Sql.named('DELETE FROM rides WHERE id = @id'),
        parameters: {'id': waitingRideId},
      );
    }
  });

  test('authenticated driver selects waiting ride', () async {
    final rideId = const Uuid().v4();

    await db.execute(
      Sql.named('''
        INSERT INTO rides (
          id, pickup, destination,
          passengers, requested_at, status
        )
        VALUES (
          @rideId, 'HTTP test pickup', 'HTTP test destination',
          2, @now, 'waitingForVehicle'
        )
      '''),
      parameters: {'rideId': rideId, 'now': DateTime.now().toUtc()},
    );

    try {
      final url = Uri.parse('$host/rides/$rideId/select');

      final token = DriverTokenService(secret: jwtSecret)
          .createToken(driverId: driverId, username: username);

      // Умишлено подаваме грешни данни в тялото.
      // Backend трябва да използва JWT и активната смяна.
      final response = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'driverId': 'fake-driver',
          'vehicleId': 'fake-vehicle',
        }),
      );

      expect(response.statusCode, 200, reason: response.body);

      final body = jsonDecode(response.body) as Map<String, dynamic>;

      expect(body['id'], rideId);
      expect(body['status'], 'accepted');
      expect(body['assignedDriverId'], driverId);
      expect(body['assignedVehicleId'], vehicleId);

      final rows = await db.execute(
        Sql.named('''
          SELECT status, assigned_driver_id, assigned_vehicle_id
          FROM rides
          WHERE id = @rideId
        '''),
        parameters: {'rideId': rideId},
      );

      expect(rows, hasLength(1));

      final saved = rows.single.toColumnMap();

      expect(saved['status'], 'accepted');
      expect(saved['assigned_driver_id'], driverId);
      expect(saved['assigned_vehicle_id'], vehicleId);

      // Проверяваме, че приетата поръчка
      // вече не присъства в общия списък.
      final waitingResponse = await http.get(
        Uri.parse('$host/driver/rides/waiting'),
        headers: {'Authorization': 'Bearer $token'},
      );

      expect(waitingResponse.statusCode, 200);

      final waitingBody =
          jsonDecode(waitingResponse.body) as Map<String, dynamic>;

      final waitingRides = waitingBody['rides'] as List<dynamic>;

      expect(
        waitingRides.any(
          (ride) => (ride as Map<String, dynamic>)['id'] == rideId,
        ),
        isFalse,
      );
    } finally {
      await db.execute(
        Sql.named('DELETE FROM rides WHERE id = @rideId'),
        parameters: {'rideId': rideId},
      );

      await db.execute(
        Sql.named('''
          UPDATE driver_queue_states
          SET availability = 'available'
          WHERE shift_id = @shiftId
        '''),
        parameters: {'shiftId': shiftId},
      );
    }
  });

  test('ride selection rejects missing or invalid JWT', () async {
    final url = Uri.parse('$host/rides/nonexistent/select');

    // Опит за вземане на поръчка без JWT.
    final noTokenResponse = await http.post(
      url,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({}),
    );

    expect(noTokenResponse.statusCode, 401);

    final noTokenBody =
        jsonDecode(noTokenResponse.body) as Map<String, dynamic>;

    expect(noTokenBody['error'], 'Authentication required.');

    // Опит с невалиден JWT.
    final invalidTokenResponse = await http.post(
      url,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer invalid-test-token',
      },
      body: jsonEncode({}),
    );

    expect(invalidTokenResponse.statusCode, 401);

    final invalidTokenBody =
        jsonDecode(invalidTokenResponse.body) as Map<String, dynamic>;

    expect(invalidTokenBody['error'], 'Invalid or expired token.');
  });

  test('authenticated ride selection returns 404 for missing ride', () async {
    final missingRideId = const Uuid().v4();

    final token = DriverTokenService(secret: jwtSecret)
        .createToken(driverId: driverId, username: username);

    final response = await http.post(
      Uri.parse('$host/rides/$missingRideId/select'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({}),
    );

    expect(response.statusCode, 404, reason: response.body);

    final body = jsonDecode(response.body) as Map<String, dynamic>;

    expect(body['error'], 'Ride not found.');
  });

  test('legacy ride promotion endpoint is unavailable', () async {
    final missingRideId = const Uuid().v4();

    final response = await http.post(
      Uri.parse('$host/rides/$missingRideId/promote'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'driverId': driverId}),
    );

    // Старият маршрут вече не трябва да съществува.
    expect(response.statusCode, 404);
  });

  test('authenticated driver completes full ride lifecycle', () async {
    final rideId = const Uuid().v4();

    await db.execute(
      Sql.named('''
        INSERT INTO rides (
          id, pickup, destination,
          passengers, requested_at, status
        )
        VALUES (
          @rideId, 'Lifecycle pickup', 'Lifecycle destination',
          2, @now, 'waitingForVehicle'
        )
      '''),
      parameters: {'rideId': rideId, 'now': DateTime.now().toUtc()},
    );

    try {
      final token = DriverTokenService(secret: jwtSecret)
          .createToken(driverId: driverId, username: username);

      final headers = {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };

      // Симулираме друг шофьор с валиден JWT.
      final otherDriverToken = DriverTokenService(
        secret: jwtSecret,
      ).createToken(driverId: const Uuid().v4(), username: 'other-test-driver');

      final otherDriverHeaders = {
        ...headers,
        'Authorization': 'Bearer $otherDriverToken',
      };

      Future<void> expectOtherDriverRejected(String action) async {
        final response = await http.post(
          Uri.parse('$host/driver/rides/$rideId/$action'),
          headers: otherDriverHeaders,
          body: action == 'complete'
              ? jsonEncode({'meterFareMinor': 1234})
              : null,
        );

        expect(response.statusCode, 409, reason: response.body);
      }

      // Невалидна сума на таксиметровия апарат.
      final invalidFareResponse = await http.post(
        Uri.parse('$host/driver/rides/$rideId/complete'),
        headers: headers,
        body: jsonEncode({'meterFareMinor': 0}),
      );

      expect(invalidFareResponse.statusCode, 400);
      expect(
        jsonDecode(invalidFareResponse.body)['error'],
        'meterFareMinor must be a positive integer.',
      );

      // Опит за приключване на несъществуваща поръчка.
      final missingRideId = const Uuid().v4();

      final missingRideResponse = await http.post(
        Uri.parse('$host/driver/rides/$missingRideId/complete'),
        headers: headers,
        body: jsonEncode({'meterFareMinor': 1234}),
      );

      expect(missingRideResponse.statusCode, 404);
      expect(jsonDecode(missingRideResponse.body)['error'], 'Ride not found.');

      // 1. Шофьорът приема поръчката.
      final selectResponse = await http.post(
        Uri.parse('$host/rides/$rideId/select'),
        headers: headers,
        body: jsonEncode({}),
      );

      expect(selectResponse.statusCode, 200, reason: selectResponse.body);

      final selected = jsonDecode(selectResponse.body) as Map<String, dynamic>;

      expect(selected['status'], 'accepted');
      expect(selected['assignedDriverId'], driverId);
      await expectOtherDriverRejected('arriving');

      // Старите маршрути без JWT трябва да са премахнати.
      for (final action in ['driver-arriving', 'start', 'complete']) {
        final legacyResponse = await http.post(
          Uri.parse('$host/rides/$rideId/$action'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'driverId': driverId, 'meterFareMinor': 1234}),
        );

        expect(
          legacyResponse.statusCode,
          404,
          reason: 'Legacy endpoint /rides/$rideId/$action is accessible.',
        );
      }

      // 2. Шофьорът пристига при клиента.
      final arrivingResponse = await http.post(
        Uri.parse('$host/driver/rides/$rideId/arriving'),
        headers: headers,
      );

      expect(arrivingResponse.statusCode, 200, reason: arrivingResponse.body);

      final arriving =
          jsonDecode(arrivingResponse.body) as Map<String, dynamic>;

      expect(arriving['status'], 'driverArriving');
      await expectOtherDriverRejected('start');

      // 3. Шофьорът започва курса.
      final startResponse = await http.post(
        Uri.parse('$host/driver/rides/$rideId/start'),
        headers: headers,
      );

      expect(startResponse.statusCode, 200, reason: startResponse.body);

      final started = jsonDecode(startResponse.body) as Map<String, dynamic>;

      expect(started['status'], 'inProgress');
      await expectOtherDriverRejected('complete');

      // 4. Шофьорът приключва курса.
      final completeResponse = await http.post(
        Uri.parse('$host/driver/rides/$rideId/complete'),
        headers: headers,
        body: jsonEncode({'meterFareMinor': 1234}),
      );

      expect(completeResponse.statusCode, 200, reason: completeResponse.body);

      final completed =
          jsonDecode(completeResponse.body) as Map<String, dynamic>;

      expect(completed['status'], 'completed');
      expect(completed['meterFareMinor'], 1234);
      expect(completed['commissionRateBps'], 1000);
      expect(completed['commissionAmountMinor'], 123);
      expect(completed['completedByDriverId'], driverId);
      expect(completed['currency'], 'EUR');
      expect(completed['completedAt'], isNotNull);

      // 5. Проверяваме реалния запис в PostgreSQL.
      final rideRows = await db.execute(
        Sql.named('''
          SELECT status, meter_fare_minor,
                 commission_amount_minor
          FROM rides
          WHERE id = @rideId
        '''),
        parameters: {'rideId': rideId},
      );

      expect(rideRows, hasLength(1));

      final saved = rideRows.single.toColumnMap();

      expect(saved['status'], 'completed');
      expect(saved['meter_fare_minor'], 1234);
      expect(saved['commission_amount_minor'], 123);

      // 6. След приключване шофьорът е свободен.
      final queueRows = await db.execute(
        Sql.named('''
          SELECT availability
          FROM driver_queue_states
          WHERE shift_id = @shiftId
        '''),
        parameters: {'shiftId': shiftId},
      );

      expect(queueRows, hasLength(1));
      expect(queueRows.single[0], 'available');
    } finally {
      // Почистваме тестовата поръчка.
      await db.execute(
        Sql.named('DELETE FROM rides WHERE id = @rideId'),
        parameters: {'rideId': rideId},
      );

      // Възстановяваме състоянието дори при грешка.
      await db.execute(
        Sql.named('''
          UPDATE driver_queue_states
          SET availability = 'available'
          WHERE shift_id = @shiftId
        '''),
        parameters: {'shiftId': shiftId},
      );
    }
  });

  test('Passenger login and current session reject bad credentials', () async {
    final wrongPassword = await http.post(
      Uri.parse('$host/passenger/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': passengerOneUsername,
        'password': 'wrong-password',
      }),
    );
    expect(wrongPassword.statusCode, 401);

    final login = await http.post(
      Uri.parse('$host/passenger/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': passengerOneUsername,
        'password': passengerOnePassword,
      }),
    );
    expect(login.statusCode, 200, reason: login.body);
    final loginBody = jsonDecode(login.body) as Map<String, dynamic>;
    expect(loginBody['passenger'], {
      'id': passengerOneId,
      'username': passengerOneUsername,
    });
    expect(loginBody['tokenType'], 'Bearer');
    final token = loginBody['token'] as String;
    final refreshToken = loginBody['refreshToken'] as String;

    final session = await http.get(
      Uri.parse('$host/passenger/session'),
      headers: {'Authorization': 'Bearer $token'},
    );
    expect(session.statusCode, 200, reason: session.body);
    expect(
      (jsonDecode(session.body) as Map<String, dynamic>)['authenticated'],
      isTrue,
    );

    final requestId = const Uuid().v4();
    final refreshBody = jsonEncode({
      'refreshToken': refreshToken,
      'refreshRequestId': requestId,
    });
    final refreshed = await http.post(
      Uri.parse('$host/passenger/session/refresh'),
      headers: {'Content-Type': 'application/json'},
      body: refreshBody,
    );
    expect(refreshed.statusCode, 200, reason: refreshed.body);
    final refreshedBody = jsonDecode(refreshed.body) as Map<String, dynamic>;
    final retry = await http.post(
      Uri.parse('$host/passenger/session/refresh'),
      headers: {'Content-Type': 'application/json'},
      body: refreshBody,
    );
    expect(retry.statusCode, 200, reason: retry.body);
    expect(
      (jsonDecode(retry.body) as Map<String, dynamic>)['refreshToken'],
      refreshedBody['refreshToken'],
    );

    final activityId = const Uuid().v4();
    final activityHeaders = {
      'Authorization': 'Bearer ${refreshedBody['token']}',
      'Content-Type': 'application/json',
    };
    final activityBody = jsonEncode({
      'eventId': activityId,
      'activityType': 'interaction',
    });
    final activity = await http.post(
      Uri.parse('$host/passenger/session/activity'),
      headers: activityHeaders,
      body: activityBody,
    );
    expect(activity.statusCode, 200, reason: activity.body);
    final activityRetry = await http.post(
      Uri.parse('$host/passenger/session/activity'),
      headers: activityHeaders,
      body: activityBody,
    );
    expect(activityRetry.statusCode, 200, reason: activityRetry.body);
    expect(
      (jsonDecode(activityRetry.body) as Map<String, dynamic>)['duplicate'],
      isTrue,
    );

    final logout = await http.post(
      Uri.parse('$host/passenger/session/logout'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'refreshToken': refreshedBody['refreshToken']}),
    );
    expect(logout.statusCode, 200, reason: logout.body);
    final afterLogout = await http.get(
      Uri.parse('$host/passenger/session'),
      headers: activityHeaders,
    );
    expect(afterLogout.statusCode, 401);
  });

  test(
    'phone-only SMS API creates and restores one stable Passenger identity',
    () async {
      var phone = '';
      final random = Random.secure();
      for (var attempt = 0; attempt < 20; attempt++) {
        final digits = List<int>.generate(6, (_) => random.nextInt(10)).join();
        final candidate = '+359888$digits';
        final exists = await db.execute(
          Sql.named('''
            SELECT EXISTS (
              SELECT 1 FROM passengers WHERE phone_e164 = @phone
              UNION ALL
              SELECT 1 FROM passenger_sms_verification_challenges
              WHERE phone_e164 = @phone
                AND status IN ('sending', 'pending', 'checking', 'send_unknown')
              UNION ALL
              SELECT 1 FROM passenger_phone_restrictions
              WHERE phone_e164 = @phone AND lifted_at IS NULL
                AND (expires_at IS NULL OR expires_at > clock_timestamp())
            )
          '''),
          parameters: {'phone': candidate},
        );
        if (exists.single[0] == false) {
          phone = candidate;
          break;
        }
      }
      expect(phone, isNotEmpty, reason: 'Could not allocate a test phone.');
      final phoneHash = Hmac(
        sha256,
        utf8.encode(smsRateSecret),
      ).convert(utf8.encode('phone:$phone')).toString();
      final ipHash = Hmac(
        sha256,
        utf8.encode(smsRateSecret),
      ).convert(utf8.encode('ip:127.0.0.1')).toString();
      final globalHash = Hmac(
        sha256,
        utf8.encode(smsRateSecret),
      ).convert(utf8.encode('global:sms')).toString();
      final challengeIds = <String>[];
      String? passengerId;
      addTearDown(() async {
        final auditParams = <String, Object?>{
          'phoneHash': phoneHash,
          'passengerId': passengerId,
        };
        final passengerParams = <String, Object?>{
          'phone': phone,
          'passengerId': passengerId,
        };
        final challengeParams = <String, Object?>{'phone': phone};
        final idSlots = <String>[];
        for (var i = 0; i < challengeIds.length; i++) {
          final key = 'challenge_$i';
          challengeParams[key] = challengeIds[i];
          auditParams[key] = challengeIds[i];
          idSlots.add('@$key::uuid');
        }
        final challengePredicate = challengeIds.isEmpty
            ? 'FALSE'
            : 'challenge_id IN (${idSlots.join(',')})';
        await db.runTx((tx) async {
          await tx.execute(
            Sql.named('''
              DELETE FROM passenger_phone_verification_audit
              WHERE phone_hash = @phoneHash
                OR passenger_id = @passengerId
                OR $challengePredicate
            '''),
            parameters: auditParams,
          );
          await tx.execute(
            Sql.named('''
              DELETE FROM passenger_activity_events
              WHERE passenger_id = @passengerId
            '''),
            parameters: {'passengerId': passengerId},
          );
          await tx.execute(
            Sql.named('''
              DELETE FROM passenger_lifecycle_events
              WHERE passenger_id = @passengerId
            '''),
            parameters: {'passengerId': passengerId},
          );
          await tx.execute(
            Sql.named('''
              DELETE FROM passenger_refresh_token_history
              WHERE session_id IN (
                SELECT session_id FROM passenger_sessions
                WHERE passenger_id = @passengerId
              )
            '''),
            parameters: {'passengerId': passengerId},
          );
          await tx.execute(
            Sql.named('''
              DELETE FROM passenger_sessions WHERE passenger_id = @passengerId
            '''),
            parameters: {'passengerId': passengerId},
          );
          await tx.execute(
            Sql.named('''
              DELETE FROM passengers
              WHERE phone_e164 = @phone OR id = @passengerId
            '''),
            parameters: passengerParams,
          );
          await tx.execute(
            Sql.named('''
              DELETE FROM passenger_sms_verification_challenges
              WHERE phone_e164 = @phone OR $challengePredicate
            '''),
            parameters: challengeParams,
          );
        });
        await db.execute(
          Sql.named('''
            DELETE FROM passenger_sms_rate_limit_buckets
            WHERE subject_hash IN (@phoneHash, @ipHash, @globalHash)
          '''),
          parameters: {
            'phoneHash': phoneHash,
            'ipHash': ipHash,
            'globalHash': globalHash,
          },
        );
      });
      final mock = MockVerifyProvider(mockSecret: smsMockSecret);
      final firstStart = await http.post(
        Uri.parse('$host/passenger/phone-verifications'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'phoneNumber': phone}),
      );
      expect(firstStart.statusCode, 202, reason: firstStart.body);
      final firstChallenge =
          (jsonDecode(firstStart.body) as Map<String, dynamic>)['challengeId']
              as String;
      challengeIds.add(firstChallenge);
      final firstVerify = await http.post(
        Uri.parse('$host/passenger/phone-verifications/$firstChallenge/verify'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'code': mock.codeForTesting(phone, firstChallenge)}),
      );
      expect(firstVerify.statusCode, 200, reason: firstVerify.body);
      final firstBody = jsonDecode(firstVerify.body) as Map<String, dynamic>;
      final passenger = firstBody['passenger'] as Map<String, dynamic>;
      passengerId = passenger['id'] as String;
      expect(passenger['username'], isNull);
      expect(passenger['authMethod'], 'phone');

      final session = await http.get(
        Uri.parse('$host/passenger/session'),
        headers: {'Authorization': 'Bearer ${firstBody['token']}'},
      );
      expect(session.statusCode, 200, reason: session.body);
      final sessionBody = jsonDecode(session.body) as Map<String, dynamic>;
      expect(sessionBody['passenger'], {
        'id': passengerId,
        'username': null,
        'authMethod': 'phone',
      });

      final secondStart = await http.post(
        Uri.parse('$host/passenger/phone-verifications'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'phoneNumber': phone}),
      );
      expect(secondStart.statusCode, 202, reason: secondStart.body);
      final secondChallenge =
          (jsonDecode(secondStart.body) as Map<String, dynamic>)['challengeId']
              as String;
      challengeIds.add(secondChallenge);
      final secondVerify = await http.post(
        Uri.parse(
          '$host/passenger/phone-verifications/$secondChallenge/verify',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'code': mock.codeForTesting(phone, secondChallenge)}),
      );
      expect(secondVerify.statusCode, 200, reason: secondVerify.body);
      final returnedPassenger =
          (jsonDecode(secondVerify.body) as Map<String, dynamic>)['passenger']
              as Map<String, dynamic>;
      expect(returnedPassenger['id'], passengerId);

      final replay = await http.post(
        Uri.parse('$host/passenger/phone-verifications/$firstChallenge/verify'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'code': mock.codeForTesting(phone, firstChallenge)}),
      );
      expect(replay.statusCode, 401);
    },
  );

  test('Passenger cannot read or cancel another Passenger ride', () async {
    final login = await http.post(
      Uri.parse('$host/passenger/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': passengerOneUsername,
        'password': passengerOnePassword,
      }),
    );
    final token =
        (jsonDecode(login.body) as Map<String, dynamic>)['token'] as String;
    final headers = {'Authorization': 'Bearer $token'};

    final ownRide = await http.get(
      Uri.parse('$host/rides/$passengerRideOneId'),
      headers: headers,
    );
    expect(ownRide.statusCode, 200, reason: ownRide.body);

    final foreignRide = await http.get(
      Uri.parse('$host/rides/$passengerRideTwoId'),
      headers: headers,
    );
    expect(foreignRide.statusCode, 404);

    final anonymousRide = await http.get(
      Uri.parse('$host/rides/$passengerRideOneId'),
    );
    expect(anonymousRide.statusCode, 401);

    await db.runTx((tx) async {
      // Startup recovery or the periodic waiting-board scan may legitimately
      // transition this fixture before the foreign cancellation is attempted.
      // Lock the row while comparing state so a concurrent scan cannot be
      // mistaken for a side effect of the unauthorized request.
      final stateBefore = await tx.execute(
        Sql.named('''
          SELECT status, passenger_id::text
          FROM rides
          WHERE id = @rideId
          FOR UPDATE
        '''),
        parameters: {'rideId': passengerRideTwoId},
      );
      expect(stateBefore, hasLength(1));
      final beforeStatus = stateBefore.single[0] as String;
      final beforeOwner = stateBefore.single[1] as String;
      expect(beforeStatus, anyOf('pending', 'waitingForVehicle'));
      expect(beforeOwner, passengerTwoId);

      final foreignCancellation = await http.post(
        Uri.parse('$host/rides/$passengerRideTwoId/cancel'),
        headers: headers,
      );
      expect(foreignCancellation.statusCode, 404);

      final stateAfter = await tx.execute(
        Sql.named('''
          SELECT status, passenger_id::text
          FROM rides
          WHERE id = @rideId
        '''),
        parameters: {'rideId': passengerRideTwoId},
      );
      expect(stateAfter, hasLength(1));
      expect(stateAfter.single[0], beforeStatus);
      expect(stateAfter.single[1], beforeOwner);
    });
  });

  test(
    'Passenger login remains available after a Backend process restart',
    () async {
      final login = await http.post(
        Uri.parse('$host/passenger/login'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'username': passengerTwoUsername,
          'password': passengerTwoPassword,
        }),
      );
      expect(login.statusCode, 200, reason: login.body);
      final token =
          (jsonDecode(login.body) as Map<String, dynamic>)['token'] as String;

      await restartTestServer();

      final session = await http.get(
        Uri.parse('$host/passenger/session'),
        headers: {'Authorization': 'Bearer $token'},
      );
      expect(session.statusCode, 200, reason: session.body);
      expect((jsonDecode(session.body) as Map<String, dynamic>)['passenger'], {
        'id': passengerTwoId,
        'username': passengerTwoUsername,
      });
    },
  );

  test(
    'End Shift returns 409 for an accepted ride without changing state',
    () async {
      final fixture = await _createEndShiftHttpFixture(db);
      final rideId = const Uuid().v4();
      final now = DateTime.now().toUtc();

      try {
        await db.execute(
          Sql.named('''
          INSERT INTO rides (
            id, pickup, destination, passengers, requested_at, status,
            assigned_driver_id, assigned_vehicle_id,
            manual_acceptance_shift_id,
            manual_acceptance_queue_priority_since
          ) VALUES (
            @rideId, 'D05 pickup', 'D05 destination', 1, @now, 'accepted',
            @driverId, @vehicleId, @shiftId, @now
          )
        '''),
          parameters: {
            'rideId': rideId,
            'now': now,
            'driverId': fixture.driverId,
            'vehicleId': fixture.vehicleId,
            'shiftId': fixture.shiftId,
          },
        );
        await db.execute(
          Sql.named('''
          UPDATE driver_queue_states
          SET availability = 'busy'
          WHERE shift_id = @shiftId
        '''),
          parameters: {'shiftId': fixture.shiftId},
        );

        final shiftBefore = await db.execute(
          Sql.named('''
          SELECT md5(to_jsonb(s)::text)
          FROM driver_shifts s WHERE id = @shiftId
        '''),
          parameters: {'shiftId': fixture.shiftId},
        );
        final queueBefore = await db.execute(
          Sql.named('''
          SELECT md5(to_jsonb(q)::text)
          FROM driver_queue_states q WHERE shift_id = @shiftId
        '''),
          parameters: {'shiftId': fixture.shiftId},
        );
        final rideBefore = await db.execute(
          Sql.named('''
          SELECT md5(to_jsonb(r)::text)
          FROM rides r WHERE id = @rideId
        '''),
          parameters: {'rideId': rideId},
        );
        final dispatchBefore = await db.execute(
          Sql.named('''
          SELECT COALESCE(
            (SELECT md5(to_jsonb(d)::text)
             FROM driver_dispatch_states d WHERE driver_id = @driverId),
            'none'
          )
        '''),
          parameters: {'driverId': fixture.driverId},
        );

        final token = DriverTokenService(
          secret: jwtSecret,
        ).createToken(driverId: fixture.driverId, username: fixture.username);
        final response = await http.post(
          Uri.parse('$host/driver/shift/end'),
          headers: {'Authorization': 'Bearer $token'},
        );

        expect(response.statusCode, 409, reason: response.body);
        expect(jsonDecode(response.body)['code'], 'activeRide');

        final shiftAfter = await db.execute(
          Sql.named('''
          SELECT md5(to_jsonb(s)::text)
          FROM driver_shifts s WHERE id = @shiftId
        '''),
          parameters: {'shiftId': fixture.shiftId},
        );
        final queueAfter = await db.execute(
          Sql.named('''
          SELECT md5(to_jsonb(q)::text)
          FROM driver_queue_states q WHERE shift_id = @shiftId
        '''),
          parameters: {'shiftId': fixture.shiftId},
        );
        final rideAfter = await db.execute(
          Sql.named('''
          SELECT md5(to_jsonb(r)::text)
          FROM rides r WHERE id = @rideId
        '''),
          parameters: {'rideId': rideId},
        );
        final dispatchAfter = await db.execute(
          Sql.named('''
          SELECT COALESCE(
            (SELECT md5(to_jsonb(d)::text)
             FROM driver_dispatch_states d WHERE driver_id = @driverId),
            'none'
          )
        '''),
          parameters: {'driverId': fixture.driverId},
        );

        expect(shiftAfter.single[0], shiftBefore.single[0]);
        expect(queueAfter.single[0], queueBefore.single[0]);
        expect(rideAfter.single[0], rideBefore.single[0]);
        expect(dispatchAfter.single[0], dispatchBefore.single[0]);

        final authenticatedRead = await http.get(
          Uri.parse('$host/driver/state'),
          headers: {'Authorization': 'Bearer $token'},
        );
        expect(authenticatedRead.statusCode, 200);
      } finally {
        await db.execute(
          Sql.named('DELETE FROM rides WHERE id = @rideId'),
          parameters: {'rideId': rideId},
        );
        await _deleteEndShiftHttpFixture(db, fixture);
      }
    },
  );

  test('successful End Shift keeps the Driver JWT valid', () async {
    final fixture = await _createEndShiftHttpFixture(db);
    final token = DriverTokenService(secret: jwtSecret)
        .createToken(driverId: fixture.driverId, username: fixture.username);

    try {
      final response = await http.post(
        Uri.parse('$host/driver/shift/end'),
        headers: {'Authorization': 'Bearer $token'},
      );
      expect(response.statusCode, 200, reason: response.body);

      final repeated = await http.post(
        Uri.parse('$host/driver/shift/end'),
        headers: {'Authorization': 'Bearer $token'},
      );
      expect(repeated.statusCode, 409, reason: repeated.body);
      expect(jsonDecode(repeated.body)['code'], 'noActiveShift');
    } finally {
      await _deleteEndShiftHttpFixture(db, fixture);
    }
  });
}

class _EndShiftHttpFixture {
  const _EndShiftHttpFixture({
    required this.driverId,
    required this.username,
    required this.vehicleId,
    required this.shiftId,
  });

  final String driverId;
  final String username;
  final String vehicleId;
  final String shiftId;
}

Future<_EndShiftHttpFixture> _createEndShiftHttpFixture(Connection db) async {
  final id = const Uuid().v4();
  final fixture = _EndShiftHttpFixture(
    driverId: 'd05-driver-$id',
    username: 'd05-http-$id',
    vehicleId: 'd05-vehicle-$id',
    shiftId: 'd05-shift-$id',
  );
  final now = DateTime.now().toUtc();

  await db.execute(
    Sql.named('''
      INSERT INTO drivers (
        id, username, password_hash, first_name, last_name, phone, created_at
      ) VALUES (
        @id, @username, 'test', 'D05', 'Test Driver', '000', @now
      )
    '''),
    parameters: {
      'id': fixture.driverId,
      'username': fixture.username,
      'now': now,
    },
  );
  await db.execute(
    Sql.named('''
      INSERT INTO vehicles (id, plate_number, created_at)
      VALUES (@id, @plate, @now)
    '''),
    parameters: {
      'id': fixture.vehicleId,
      'plate': fixture.vehicleId,
      'now': now,
    },
  );
  await PostgresDriverShiftRepository(database: db).startShift(
    shiftId: fixture.shiftId,
    driverId: fixture.driverId,
    vehicleId: fixture.vehicleId,
    startedAt: now,
  );

  return fixture;
}

Future<void> _deleteEndShiftHttpFixture(
  Connection db,
  _EndShiftHttpFixture fixture,
) async {
  await db.execute(
    Sql.named('DELETE FROM driver_queue_states WHERE shift_id = @id'),
    parameters: {'id': fixture.shiftId},
  );
  await db.execute(
    Sql.named('DELETE FROM driver_shifts WHERE id = @id'),
    parameters: {'id': fixture.shiftId},
  );
  await db.execute(
    Sql.named('DELETE FROM driver_dispatch_states WHERE driver_id = @id'),
    parameters: {'id': fixture.driverId},
  );
  await db.execute(
    Sql.named('DELETE FROM vehicles WHERE id = @id'),
    parameters: {'id': fixture.vehicleId},
  );
  await db.execute(
    Sql.named('DELETE FROM drivers WHERE id = @id'),
    parameters: {'id': fixture.driverId},
  );
}
