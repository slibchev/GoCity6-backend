import 'ride_request.dart';

class AtomicWaitingBoardCancellationConflictException implements Exception {
  const AtomicWaitingBoardCancellationConflictException();
}

/// Atomically classifies customer cancellation of a waiting-board ride.
abstract interface class AtomicWaitingBoardCancellationRepository {
  Future<RideRequest> cancelWaitingBoardRide({required String rideId});
}
