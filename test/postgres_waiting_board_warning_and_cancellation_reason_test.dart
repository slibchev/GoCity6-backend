import 'dart:io';

import 'package:gocity6_backend/dispatch/postgres_atomic_ride_bonus_decision_repository.dart';
import 'package:gocity6_backend/ride/postgres_ride_request_repository.dart';
import 'package:gocity6_backend/ride/postgres_waiting_ride_expiration_repository.dart';
import 'package:gocity6_backend/ride/ride_lifecycle_service.dart';
import 'package:gocity6_backend/ride/ride_request.dart';
import 'package:gocity6_backend/ride/ride_request_status.dart';
import 'package:postgres/postgres.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

Future<Connection> _connectToIsolatedTestDatabase() async {
  const requiredUser = 'city6_test_runner';
  final username = Platform.environment['CITY6_TEST_DB_USER'];
  final password = Platform.environment['CITY6_TEST_DB_PASSWORD'];
  final port = int.tryParse(Platform.environment['CITY6_TEST_DB_PORT'] ?? '');

  if (username != requiredUser || password == null || password.isEmpty) {
    fail(
      'This integration test requires the protected city6_test_runner credential.',
    );
  }
  if (port != 5433) {
    fail(
      'This integration test is restricted to isolated PostgreSQL port 5433.',
    );
  }

  final connection = await Connection.open(
    Endpoint(
      host: '127.0.0.1',
      port: port!,
      database: 'city6_test',
      username: username,
      password: password,
    ),
    settings: const ConnectionSettings(sslMode: SslMode.disable),
  );
  final identity = await connection.execute(
    'SELECT current_database(), current_user, inet_server_addr()::text, inet_server_port()',
  );
  final row = identity.single;
  expect(row[0], 'city6_test');
  expect(row[1], requiredUser);
  expect(row[2], '127.0.0.1/32');
  expect(row[3], 5433);
  return connection;
}

RideRequest _ride({
  required String id,
  required DateTime requestedAt,
  RideRequestStatus status = RideRequestStatus.pending,
  RideCancellationReason? cancellationReason,
}) => RideRequest(
  id: id,
  pickup: 'Isolated waiting-board test pickup',
  destination: 'Isolated waiting-board test destination',
  passengers: 1,
  requestedAt: requestedAt,
  status: status,
  cancellationReason: cancellationReason,
);

void main() {
  late Connection database;
  var databaseConnected = false;
  late PostgresRideRequestRepository rideRepository;
  final fixtureIds = <String>{};
  const uuid = Uuid();

  setUpAll(() async {
    database = await _connectToIsolatedTestDatabase();
    databaseConnected = true;
    rideRepository = PostgresRideRequestRepository(database: database);
  });

  tearDown(() async {
    for (final rideId in fixtureIds.toList()) {
      await database.execute(
        Sql.named('DELETE FROM rides WHERE id = @rideId'),
        parameters: {'rideId': rideId},
      );
      fixtureIds.remove(rideId);
    }
  });

  tearDownAll(() async {
    if (databaseConnected) await database.close();
  });

  Future<RideRequest> createWaitingRide({Duration age = Duration.zero}) async {
    final id = uuid.v4();
    fixtureIds.add(id);
    final pending = _ride(
      id: id,
      requestedAt: DateTime.now().toUtc().subtract(age),
    );
    await rideRepository.save(pending);
    await rideRepository.save(
      pending.transitionTo(RideRequestStatus.waitingForVehicle),
    );
    return (await rideRepository.findById(id))!;
  }

  test(
    'database records first waiting entry and preserves it on re-entry',
    () async {
      final ride = await createWaitingRide();
      final firstEntry = ride.waitingBoardEnteredAt;
      expect(firstEntry, isNotNull);

      final dbNowResult = await database.execute(
        Sql.named('SELECT clock_timestamp() AS now'),
      );
      final dbNow = dbNowResult.single.toColumnMap()['now'] as DateTime;
      expect(
        firstEntry!.isBefore(dbNow.toUtc()) || firstEntry == dbNow.toUtc(),
        isTrue,
      );
      expect(
        dbNow.toUtc().difference(firstEntry),
        lessThan(const Duration(seconds: 10)),
      );

      await rideRepository.save(ride.copyWith(passengers: 2));
      expect(
        (await rideRepository.findById(ride.id))?.waitingBoardEnteredAt,
        firstEntry,
      );

      final reserved = ride.transitionTo(RideRequestStatus.reserved);
      await rideRepository.save(reserved);
      await rideRepository.save(
        reserved.transitionTo(RideRequestStatus.waitingForVehicle),
      );
      expect(
        (await rideRepository.findById(ride.id))?.waitingBoardEnteredAt,
        firstEntry,
      );
    },
  );

  test('customer cancellation records its cause atomically', () async {
    final ride = await createWaitingRide();
    final lifecycle = RideLifecycleService(repository: rideRepository);

    final cancelled = await lifecycle.cancelRide(ride.id);
    expect(cancelled.status, RideRequestStatus.cancelled);
    expect(
      cancelled.cancellationReason,
      RideCancellationReason.customerCancelled,
    );
    expect(
      (await rideRepository.findById(ride.id))?.cancellationReason,
      RideCancellationReason.customerCancelled,
    );
  });

  test(
    'repository save preserves an established cancellation reason',
    () async {
      final customerCancelled = _ride(
        id: uuid.v4(),
        requestedAt: DateTime.now().toUtc(),
        status: RideRequestStatus.cancelled,
        cancellationReason: RideCancellationReason.customerCancelled,
      );
      final noVehicleFound = _ride(
        id: uuid.v4(),
        requestedAt: DateTime.now().toUtc(),
        status: RideRequestStatus.cancelled,
        cancellationReason: RideCancellationReason.noVehicleFound,
      );
      final firstReasonMissing = _ride(
        id: uuid.v4(),
        requestedAt: DateTime.now().toUtc(),
        status: RideRequestStatus.cancelled,
      );
      fixtureIds.addAll([
        customerCancelled.id,
        noVehicleFound.id,
        firstReasonMissing.id,
      ]);
      await rideRepository.save(customerCancelled);
      await rideRepository.save(noVehicleFound);
      await rideRepository.save(firstReasonMissing);

      await rideRepository.save(
        _ride(
          id: customerCancelled.id,
          requestedAt: customerCancelled.requestedAt,
          status: RideRequestStatus.cancelled,
          cancellationReason: RideCancellationReason.noVehicleFound,
        ).copyWith(passengers: 2),
      );
      await rideRepository.save(
        _ride(
          id: customerCancelled.id,
          requestedAt: customerCancelled.requestedAt,
          status: RideRequestStatus.cancelled,
        ).copyWith(passengers: 3),
      );
      await rideRepository.save(
        _ride(
          id: noVehicleFound.id,
          requestedAt: noVehicleFound.requestedAt,
          status: RideRequestStatus.cancelled,
          cancellationReason: RideCancellationReason.customerCancelled,
        ),
      );
      await rideRepository.save(
        _ride(
          id: firstReasonMissing.id,
          requestedAt: firstReasonMissing.requestedAt,
          status: RideRequestStatus.cancelled,
          cancellationReason: RideCancellationReason.noVehicleFound,
        ),
      );

      final savedCustomerCancellation = (await rideRepository.findById(
        customerCancelled.id,
      ))!;
      expect(
        savedCustomerCancellation.cancellationReason,
        RideCancellationReason.customerCancelled,
      );
      expect(savedCustomerCancellation.passengers, 3);
      expect(
        (await rideRepository.findById(noVehicleFound.id))?.cancellationReason,
        RideCancellationReason.noVehicleFound,
      );
      expect(
        (await rideRepository.findById(firstReasonMissing.id))
            ?.cancellationReason,
        RideCancellationReason.noVehicleFound,
      );
    },
  );

  test('all atomic dispatch-to-waiting paths stamp the first entry', () async {
    final submittedRide = _ride(
      id: uuid.v4(),
      requestedAt: DateTime.now().toUtc(),
    );
    fixtureIds.add(submittedRide.id);
    final submitted = await RideLifecycleService(repository: rideRepository)
        .submitRide(submittedRide);
    expect(submitted.status, RideRequestStatus.waitingForVehicle);
    expect(submitted.waitingBoardEnteredAt, isNotNull);

    final bonusDecisions = PostgresAtomicRideBonusDecisionRepository(
      database: database,
    );

    final roundOneDeclined = _ride(
      id: uuid.v4(),
      requestedAt: DateTime.now().toUtc(),
    );
    fixtureIds.add(roundOneDeclined.id);
    await rideRepository.save(roundOneDeclined);
    await database.execute(
      Sql.named('''
        UPDATE rides
        SET bonus_decision = 'awaiting_customer'
        WHERE id = @rideId
      '''),
      parameters: {'rideId': roundOneDeclined.id},
    );
    await bonusDecisions.declineBonusAndMoveToWaitingForVehicle(
      rideId: roundOneDeclined.id,
    );
    final declined = await rideRepository.findById(roundOneDeclined.id);
    expect(declined?.status, RideRequestStatus.waitingForVehicle);
    expect(declined?.waitingBoardEnteredAt, isNotNull);
    expect(declined?.bonusDecision, RideBonusDecision.declined);

    final noRoundOneOffers = _ride(
      id: uuid.v4(),
      requestedAt: DateTime.now().toUtc(),
    );
    fixtureIds.add(noRoundOneOffers.id);
    await rideRepository.save(noRoundOneOffers);
    await bonusDecisions.moveRoundOneWithoutOffersToWaitingForVehicle(
      rideId: noRoundOneOffers.id,
    );
    expect(
      (await rideRepository.findById(noRoundOneOffers.id))
          ?.waitingBoardEnteredAt,
      isNotNull,
    );

    final roundTwo = _ride(id: uuid.v4(), requestedAt: DateTime.now().toUtc())
        .copyWith(
          dispatchRound: 2,
          driverBonusMinor: 500,
          bonusDecision: RideBonusDecision.accepted,
        );
    fixtureIds.add(roundTwo.id);
    await rideRepository.save(roundTwo);
    await bonusDecisions.moveRoundTwoBonusToWaitingForVehicle(
      rideId: roundTwo.id,
    );
    final roundTwoWaiting = await rideRepository.findById(roundTwo.id);
    expect(roundTwoWaiting?.status, RideRequestStatus.waitingForVehicle);
    expect(roundTwoWaiting?.waitingBoardEnteredAt, isNotNull);
  });

  test('30-minute expiry records no_vehicle_found', () async {
    final staleWaiting = await createWaitingRide(
      age: const Duration(minutes: 31),
    );
    final unrelatedExpired = await database.execute(
      Sql.named('''
        SELECT count(*) AS count
        FROM rides
        WHERE status = 'waitingForVehicle'
          AND requested_at <= clock_timestamp() - INTERVAL '30 minutes'
          AND id <> @rideId
      '''),
      parameters: {'rideId': staleWaiting.id},
    );
    expect(
      unrelatedExpired.single.toColumnMap()['count'],
      0,
      reason: 'Refusing to run the global expiry sweep if unrelated stale fixtures exist.',
    );

    final batch = await PostgresWaitingRideExpirationRepository(
      database: database,
    ).cancelExpiredWaitingRides(limit: 1);
    expect(batch.cancelledRideIds, contains(staleWaiting.id));
    final expired = await rideRepository.findById(staleWaiting.id);
    expect(expired?.status, RideRequestStatus.cancelled);
    expect(expired?.cancellationReason, RideCancellationReason.noVehicleFound);
  });

  test('expiry uses the exact 30-minute requestedAt boundary', () async {
    final unrelatedExpired = await database.execute(
      Sql("""
        SELECT count(*) AS count
        FROM rides
        WHERE status = 'waitingForVehicle'
          AND requested_at <= clock_timestamp() - INTERVAL '30 minutes'
      """),
    );
    expect(
      unrelatedExpired.single.toColumnMap()['count'],
      0,
      reason: 'Refusing to sweep any pre-existing expired waiting fixtures.',
    );

    final under = await createWaitingRide();
    final exact = await createWaitingRide();
    final over = await createWaitingRide();
    await database.execute(
      Sql.named('''
        UPDATE rides
        SET requested_at = CASE id
          WHEN @underId THEN clock_timestamp() - INTERVAL '29 minutes 59 seconds'
          WHEN @exactId THEN clock_timestamp() - INTERVAL '30 minutes'
          WHEN @overId THEN clock_timestamp() - INTERVAL '30 minutes 1 second'
        END
        WHERE id IN (@underId, @exactId, @overId)
      '''),
      parameters: {'underId': under.id, 'exactId': exact.id, 'overId': over.id},
    );

    final batch = await PostgresWaitingRideExpirationRepository(
      database: database,
    ).cancelExpiredWaitingRides(limit: 10);
    expect(batch.cancelledRideIds, containsAll([exact.id, over.id]));
    expect(batch.cancelledRideIds, isNot(contains(under.id)));
    expect(
      (await rideRepository.findById(under.id))?.status,
      RideRequestStatus.waitingForVehicle,
    );
    expect(
      (await rideRepository.findById(exact.id))?.cancellationReason,
      RideCancellationReason.noVehicleFound,
    );
    expect(
      (await rideRepository.findById(over.id))?.cancellationReason,
      RideCancellationReason.noVehicleFound,
    );
  });

  test(
    'customer cancellation and expiry cannot overwrite each other',
    () async {
      final staleWaiting = await createWaitingRide(
        age: const Duration(minutes: 31),
      );
      final unrelatedExpired = await database.execute(
        Sql.named('''
        SELECT count(*) AS count
        FROM rides
        WHERE status = 'waitingForVehicle'
          AND requested_at <= clock_timestamp() - INTERVAL '30 minutes'
          AND id <> @rideId
      '''),
        parameters: {'rideId': staleWaiting.id},
      );
      expect(unrelatedExpired.single.toColumnMap()['count'], 0);

      final lifecycle = RideLifecycleService(repository: rideRepository);
      // A separate PostgreSQL session ensures both operations contend for the
      // ride row instead of being serialized by one connection.
      final expiryConnection = await _connectToIsolatedTestDatabase();
      try {
        final expiration = PostgresWaitingRideExpirationRepository(
          database: expiryConnection,
        );
        final outcomes = await Future.wait<Object>([
          lifecycle
              .cancelRide(staleWaiting.id)
              .then<Object>((ride) => ride, onError: (Object error) => error),
          expiration.cancelExpiredWaitingRides(limit: 1),
        ]);
        expect(outcomes, hasLength(2));
      } finally {
        await expiryConnection.close();
      }

      final finalRide = await rideRepository.findById(staleWaiting.id);
      expect(finalRide?.status, RideRequestStatus.cancelled);
      expect(
        finalRide?.cancellationReason,
        anyOf(
          RideCancellationReason.customerCancelled,
          RideCancellationReason.noVehicleFound,
        ),
      );
    },
  );
}
