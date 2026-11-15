import 'package:gocity6_backend/ride/ride_request.dart';
import 'package:gocity6_backend/ride/ride_request_status.dart';
import 'package:gocity6_backend/ride/waiting_board_status.dart';
import 'package:test/test.dart';

void main() {
  final enteredAt = DateTime.utc(2026, 11, 15, 12);

  RideRequest ride({
    DateTime? waitingBoardEnteredAt,
    bool legacyWithoutEntryTime = false,
    RideRequestStatus status = RideRequestStatus.waitingForVehicle,
    RideCancellationReason? cancellationReason,
  }) => RideRequest(
    id: 'ride-001',
    pickup: 'Pickup',
    destination: 'Destination',
    passengers: 1,
    requestedAt: enteredAt,
    waitingBoardEnteredAt: legacyWithoutEntryTime
        ? null
        : waitingBoardEnteredAt ?? enteredAt,
    status: status,
    cancellationReason: cancellationReason,
  );

  test('warning remains false just before the five-minute boundary', () {
    final json = waitingBoardStatusJson(
      ride(),
      serverNow: enteredAt.add(
        const Duration(minutes: 5) - const Duration(microseconds: 1),
      ),
    );

    expect(json['waitingWarningRequired'], isFalse);
    expect(json['waitingBoardEnteredAt'], enteredAt.toIso8601String());
    expect(
      json['waitingWarningAt'],
      enteredAt.add(const Duration(minutes: 5)).toIso8601String(),
    );
  });

  test('warning becomes true at exactly five minutes', () {
    final json = waitingBoardStatusJson(
      ride(),
      serverNow: enteredAt.add(const Duration(minutes: 5)),
    );
    expect(json['waitingWarningRequired'], isTrue);
  });

  test('accepted rides and legacy rows do not request a warning', () {
    expect(
      waitingBoardStatusJson(
        ride(status: RideRequestStatus.accepted),
        serverNow: enteredAt.add(const Duration(minutes: 10)),
      )['waitingWarningRequired'],
      isFalse,
    );
    final legacy = waitingBoardStatusJson(
      ride(legacyWithoutEntryTime: true),
      serverNow: enteredAt.add(const Duration(hours: 1)),
    );
    expect(legacy['waitingBoardEnteredAt'], isNull);
    expect(legacy['waitingWarningAt'], isNull);
    expect(legacy['waitingWarningRequired'], isFalse);
  });

  test('cancellation reason serializes only when established', () {
    expect(
      waitingBoardStatusJson(
        ride(cancellationReason: RideCancellationReason.noVehicleFound),
      )['cancellationReason'],
      'no_vehicle_found',
    );
    expect(waitingBoardStatusJson(ride())['cancellationReason'], isNull);
  });
}
