import 'ride_request.dart';
import 'ride_request_status.dart';

const waitingBoardWarningDelay = Duration(minutes: 5);

/// API fields describing the persisted waiting-board entry and warning state.
///
/// The entry timestamp is written by PostgreSQL. The warning flag is derived
/// from the Backend's current UTC time and never mutates the ride on GET.
Map<String, Object?> waitingBoardStatusJson(
  RideRequest ride, {
  DateTime? serverNow,
}) {
  final enteredAt = ride.waitingBoardEnteredAt?.toUtc();
  final warningAt = enteredAt?.add(waitingBoardWarningDelay);
  final now = (serverNow ?? DateTime.now()).toUtc();

  return {
    'waitingBoardEnteredAt': enteredAt?.toIso8601String(),
    'waitingWarningAt': warningAt?.toIso8601String(),
    'waitingWarningRequired':
        ride.status == RideRequestStatus.waitingForVehicle &&
        warningAt != null &&
        !now.isBefore(warningAt),
    'cancellationReason': ride.cancellationReason?.databaseValue,
  };
}
