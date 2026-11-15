import 'package:gocity6_backend/ride/in_memory_ride_request_repository.dart';
import 'package:gocity6_backend/ride/ride_request.dart';
import 'package:gocity6_backend/ride/ride_request_status.dart';
import 'package:test/test.dart';

void main() {
  RideRequest createRide({
    required String id,
    RideRequestStatus status = RideRequestStatus.waitingForVehicle,
    RideCancellationReason? cancellationReason,
    String? assignedDriverId,
    String? assignedVehicleId,
  }) {
    return RideRequest(
      id: id,
      pickup: 'Pickup $id',
      destination: 'Destination $id',
      passengers: 1,
      requestedAt: DateTime(2026, 9, 26, 17, 0),
      status: status,
      cancellationReason: cancellationReason,
      assignedDriverId: assignedDriverId,
      assignedVehicleId: assignedVehicleId,
    );
  }

  test('findById returns stored ride', () async {
    final ride = createRide(id: 'ride-001');

    final repository = InMemoryRideRequestRepository([ride]);

    final result = await repository.findById('ride-001');

    expect(result, same(ride));
  });

  test('findById returns null for missing ride', () async {
    final repository = InMemoryRideRequestRepository();

    final result = await repository.findById('missing');

    expect(result, isNull);
  });

  test('save stores a new waiting ride with its first entry time', () async {
    final repository = InMemoryRideRequestRepository();

    final ride = createRide(id: 'ride-001');

    await repository.save(ride);

    final stored = await repository.findById('ride-001');

    expect(stored?.id, ride.id);
    expect(stored?.waitingBoardEnteredAt, isNotNull);
  });

  test(
    'waiting board entry time is first-entry only and legacy null is safe',
    () async {
      final enteredAt = DateTime.utc(2026, 11, 15, 12);
      final repository = InMemoryRideRequestRepository.withClock(
        clock: () => enteredAt,
      );
      final pendingRide = createRide(
        id: 'new-ride',
        status: RideRequestStatus.pending,
      );

      await repository.save(pendingRide);
      await repository.save(
        pendingRide.transitionTo(RideRequestStatus.waitingForVehicle),
      );
      final firstWaiting = await repository.findById('new-ride');
      expect(firstWaiting?.waitingBoardEnteredAt, enteredAt);

      await repository.save(
        firstWaiting!.transitionTo(RideRequestStatus.reserved),
      );
      await repository.save(
        (await repository.findById('new-ride'))!
            .transitionTo(RideRequestStatus.waitingForVehicle),
      );
      expect(
        (await repository.findById('new-ride'))?.waitingBoardEnteredAt,
        enteredAt,
      );

      final legacyRide = createRide(id: 'legacy');
      final legacyRepository = InMemoryRideRequestRepository.withClock(
        initialRides: [legacyRide],
        clock: () => enteredAt,
      );
      await legacyRepository.save(legacyRide);
      expect(
        (await legacyRepository.findById('legacy'))?.waitingBoardEnteredAt,
        isNull,
      );
    },
  );

  test('save replaces ride with the same id', () async {
    final originalRide = createRide(id: 'ride-001');

    final repository = InMemoryRideRequestRepository([originalRide]);

    final updatedRide = originalRide.transitionTo(RideRequestStatus.accepted);

    await repository.save(updatedRide);

    final stored = await repository.findById('ride-001');

    expect(stored?.status, RideRequestStatus.accepted);
  });

  test('save preserves established cancellation reasons', () async {
    final customerCancelled = createRide(
      id: 'customer-cancelled',
      status: RideRequestStatus.cancelled,
      cancellationReason: RideCancellationReason.customerCancelled,
    );
    final noVehicleFound = createRide(
      id: 'no-vehicle-found',
      status: RideRequestStatus.cancelled,
      cancellationReason: RideCancellationReason.noVehicleFound,
    );
    final firstReasonMissing = createRide(
      id: 'first-reason-missing',
      status: RideRequestStatus.cancelled,
    );
    final repository = InMemoryRideRequestRepository([
      customerCancelled,
      noVehicleFound,
      firstReasonMissing,
    ]);

    await repository.save(
      createRide(
        id: customerCancelled.id,
        status: RideRequestStatus.cancelled,
        cancellationReason: RideCancellationReason.noVehicleFound,
      ).copyWith(passengers: 2),
    );
    await repository.save(
      createRide(
        id: customerCancelled.id,
        status: RideRequestStatus.cancelled,
      ).copyWith(passengers: 3),
    );
    await repository.save(
      createRide(
        id: noVehicleFound.id,
        status: RideRequestStatus.cancelled,
        cancellationReason: RideCancellationReason.customerCancelled,
      ),
    );
    await repository.save(
      createRide(
        id: firstReasonMissing.id,
        status: RideRequestStatus.cancelled,
        cancellationReason: RideCancellationReason.noVehicleFound,
      ),
    );

    final savedCustomerCancellation = (await repository.findById(
      customerCancelled.id,
    ))!;
    expect(
      savedCustomerCancellation.cancellationReason,
      RideCancellationReason.customerCancelled,
    );
    expect(savedCustomerCancellation.passengers, 3);
    expect(
      (await repository.findById(noVehicleFound.id))?.cancellationReason,
      RideCancellationReason.noVehicleFound,
    );
    expect(
      (await repository.findById(firstReasonMissing.id))?.cancellationReason,
      RideCancellationReason.noVehicleFound,
    );
  });

  test(
    'findByAssignedDriverId returns only rides assigned to driver',
    () async {
      final firstDriverRide = createRide(
        id: 'ride-001',
        status: RideRequestStatus.inProgress,
        assignedDriverId: 'driver-001',
        assignedVehicleId: 'vehicle-001',
      );

      final secondDriverRide = createRide(
        id: 'ride-002',
        status: RideRequestStatus.reserved,
        assignedDriverId: 'driver-001',
        assignedVehicleId: 'vehicle-001',
      );

      final otherDriverRide = createRide(
        id: 'ride-003',
        status: RideRequestStatus.accepted,
        assignedDriverId: 'driver-002',
        assignedVehicleId: 'vehicle-002',
      );

      final unassignedRide = createRide(id: 'ride-004');

      final repository = InMemoryRideRequestRepository([
        firstDriverRide,
        secondDriverRide,
        otherDriverRide,
        unassignedRide,
      ]);

      final result = await repository.findByAssignedDriverId('driver-001');

      expect(result, hasLength(2));

      expect(result.map((ride) => ride.id).toSet(), {'ride-001', 'ride-002'});
    },
  );

  test(
    'findWaitingForVehicle returns only free waiting rides in order',
    () async {
      final oldest = createRide(id: 'ride-b')
          .copyWith(requestedAt: DateTime.utc(2026, 10, 1, 10));

      final newerA = createRide(id: 'ride-a')
          .copyWith(requestedAt: DateTime.utc(2026, 10, 1, 10, 20));

      final newerC = createRide(id: 'ride-c')
          .copyWith(requestedAt: DateTime.utc(2026, 10, 1, 10, 20));

      final assigned = createRide(
        id: 'ride-assigned',
        assignedDriverId: 'driver-001',
        assignedVehicleId: 'vehicle-001',
      );

      final accepted = createRide(
        id: 'ride-accepted',
        status: RideRequestStatus.accepted,
      );

      final repository = InMemoryRideRequestRepository.withClock(
        initialRides: [newerC, assigned, accepted, oldest, newerA],
        clock: () => DateTime.utc(2026, 10, 1, 10, 25),
      );

      final result = await repository.findWaitingForVehicle();

      expect(result.map((ride) => ride.id).toList(), [
        'ride-b',
        'ride-a',
        'ride-c',
      ]);
    },
  );

  test(
    'findWaitingForVehicle excludes rides aged 30 minutes or more',
    () async {
      final now = DateTime.utc(2026, 10, 1, 11);
      final justUnderThirtyMinutes = createRide(id: 'ride-under-cutoff')
          .copyWith(
            requestedAt: now.subtract(
              const Duration(minutes: 30) - const Duration(microseconds: 1),
            ),
          );
      final exactlyThirtyMinutes = createRide(id: 'ride-at-cutoff')
          .copyWith(requestedAt: now.subtract(const Duration(minutes: 30)));
      final overThirtyMinutes = createRide(id: 'ride-over-cutoff').copyWith(
        requestedAt: now.subtract(const Duration(minutes: 30, microseconds: 1)),
      );

      final repository = InMemoryRideRequestRepository.withClock(
        initialRides: [
          justUnderThirtyMinutes,
          exactlyThirtyMinutes,
          overThirtyMinutes,
        ],
        clock: () => now,
      );

      final waiting = await repository.findWaitingForVehicle();

      expect(waiting.map((ride) => ride.id), ['ride-under-cutoff']);
    },
  );
}
