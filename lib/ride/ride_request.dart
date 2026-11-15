import 'ride_money.dart';
import 'ride_request_status.dart';
import 'ride_state_machine.dart';

const Object _notProvided = Object();

enum RideBonusDecision {
  notOffered,
  awaitingCustomer,
  accepted,
  declined;

  String get databaseValue {
    switch (this) {
      case RideBonusDecision.notOffered:
        return 'not_offered';
      case RideBonusDecision.awaitingCustomer:
        return 'awaiting_customer';
      case RideBonusDecision.accepted:
        return 'accepted';
      case RideBonusDecision.declined:
        return 'declined';
    }
  }

  static RideBonusDecision fromDatabaseValue(String value) {
    switch (value) {
      case 'not_offered':
        return RideBonusDecision.notOffered;
      case 'awaiting_customer':
        return RideBonusDecision.awaitingCustomer;
      case 'accepted':
        return RideBonusDecision.accepted;
      case 'declined':
        return RideBonusDecision.declined;
      default:
        throw ArgumentError.value(
          value,
          'value',
          'Unknown ride bonus decision.',
        );
    }
  }
}

/// The established reason for cancelling a ride, when it is known.
///
/// Older rows and cancellation paths without reliable cause remain null.
enum RideCancellationReason {
  customerCancelled('customer_cancelled'),
  noVehicleFound('no_vehicle_found');

  const RideCancellationReason(this.databaseValue);

  final String databaseValue;

  static RideCancellationReason? fromDatabaseValue(String? value) {
    if (value == null) return null;
    return RideCancellationReason.values.firstWhere(
      (reason) => reason.databaseValue == value,
      orElse: () => throw ArgumentError.value(
        value,
        'value',
        'Unknown ride cancellation reason.',
      ),
    );
  }
}

class RideRequest {
  static const int normalDispatchRound = 1;
  static const int bonusDispatchRound = 2;

  static const int noDriverBonusMinor = 0;
  static const int driverBonusFiveEuroMinor = 500;

  final String id;
  final String? clientRequestId;
  final String? passengerId;

  final String pickup;
  final String? pickupDisplayAddress;
  final double? pickupLatitude;
  final double? pickupLongitude;
  final String destination;
  final double? destinationLatitude;
  final double? destinationLongitude;

  final int passengers;
  final bool hasLuggage;

  final DateTime requestedAt;
  final DateTime? waitingBoardEnteredAt;
  final RideRequestStatus status;
  final RideCancellationReason? cancellationReason;

  final String? assignedDriverId;
  final String? assignedVehicleId;

  final int dispatchRound;
  final int driverBonusMinor;
  final RideBonusDecision bonusDecision;

  final String currency;
  final int? meterFareMinor;
  final int? commissionRateBps;
  final int? commissionAmountMinor;

  final String? completedByDriverId;
  final DateTime? completedAt;

  const RideRequest({
    required this.id,
    this.clientRequestId,
    this.passengerId,
    required this.pickup,
    this.pickupDisplayAddress,
    this.pickupLatitude,
    this.pickupLongitude,
    required this.destination,
    this.destinationLatitude,
    this.destinationLongitude,
    required this.passengers,
    this.hasLuggage = false,
    required this.requestedAt,
    this.waitingBoardEnteredAt,
    this.status = RideRequestStatus.pending,
    this.cancellationReason,
    this.assignedDriverId,
    this.assignedVehicleId,
    this.dispatchRound = normalDispatchRound,
    this.driverBonusMinor = noDriverBonusMinor,
    this.bonusDecision = RideBonusDecision.notOffered,
    this.currency = RideMoney.currency,
    this.meterFareMinor,
    this.commissionRateBps,
    this.commissionAmountMinor,
    this.completedByDriverId,
    this.completedAt,
  }) : assert(
         dispatchRound == normalDispatchRound ||
             dispatchRound == bonusDispatchRound,
       ),
       assert(
         driverBonusMinor == noDriverBonusMinor ||
             driverBonusMinor == driverBonusFiveEuroMinor,
       ),
       assert(
         (dispatchRound == normalDispatchRound &&
                 driverBonusMinor == noDriverBonusMinor &&
                 bonusDecision != RideBonusDecision.accepted) ||
             (dispatchRound == bonusDispatchRound &&
                 driverBonusMinor == driverBonusFiveEuroMinor &&
                 bonusDecision == RideBonusDecision.accepted),
       );

  RideRequest copyWith({
    String? id,
    String? clientRequestId,
    String? passengerId,
    String? pickup,
    Object? pickupDisplayAddress = _notProvided,
    Object? pickupLatitude = _notProvided,
    Object? pickupLongitude = _notProvided,
    String? destination,
    Object? destinationLatitude = _notProvided,
    Object? destinationLongitude = _notProvided,
    int? passengers,
    bool? hasLuggage,
    DateTime? requestedAt,
    Object? waitingBoardEnteredAt = _notProvided,
    RideCancellationReason? cancellationReason,
    Object? assignedDriverId = _notProvided,
    Object? assignedVehicleId = _notProvided,
    int? dispatchRound,
    int? driverBonusMinor,
    RideBonusDecision? bonusDecision,
    String? currency,
    Object? meterFareMinor = _notProvided,
    Object? commissionRateBps = _notProvided,
    Object? commissionAmountMinor = _notProvided,
    Object? completedByDriverId = _notProvided,
    Object? completedAt = _notProvided,
  }) {
    return RideRequest(
      id: id ?? this.id,
      clientRequestId: clientRequestId ?? this.clientRequestId,
      passengerId: passengerId ?? this.passengerId,
      pickup: pickup ?? this.pickup,
      pickupDisplayAddress: identical(pickupDisplayAddress, _notProvided)
          ? this.pickupDisplayAddress
          : pickupDisplayAddress as String?,
      pickupLatitude: identical(pickupLatitude, _notProvided)
          ? this.pickupLatitude
          : pickupLatitude as double?,
      pickupLongitude: identical(pickupLongitude, _notProvided)
          ? this.pickupLongitude
          : pickupLongitude as double?,
      destination: destination ?? this.destination,
      destinationLatitude: identical(destinationLatitude, _notProvided)
          ? this.destinationLatitude
          : destinationLatitude as double?,
      destinationLongitude: identical(destinationLongitude, _notProvided)
          ? this.destinationLongitude
          : destinationLongitude as double?,
      passengers: passengers ?? this.passengers,
      hasLuggage: hasLuggage ?? this.hasLuggage,
      requestedAt: requestedAt ?? this.requestedAt,
      waitingBoardEnteredAt: identical(waitingBoardEnteredAt, _notProvided)
          ? this.waitingBoardEnteredAt
          : waitingBoardEnteredAt as DateTime?,
      status: status,
      cancellationReason: cancellationReason ?? this.cancellationReason,
      assignedDriverId: identical(assignedDriverId, _notProvided)
          ? this.assignedDriverId
          : assignedDriverId as String?,
      assignedVehicleId: identical(assignedVehicleId, _notProvided)
          ? this.assignedVehicleId
          : assignedVehicleId as String?,
      dispatchRound: dispatchRound ?? this.dispatchRound,
      driverBonusMinor: driverBonusMinor ?? this.driverBonusMinor,
      bonusDecision: bonusDecision ?? this.bonusDecision,
      currency: currency ?? this.currency,
      meterFareMinor: identical(meterFareMinor, _notProvided)
          ? this.meterFareMinor
          : meterFareMinor as int?,
      commissionRateBps: identical(commissionRateBps, _notProvided)
          ? this.commissionRateBps
          : commissionRateBps as int?,
      commissionAmountMinor: identical(commissionAmountMinor, _notProvided)
          ? this.commissionAmountMinor
          : commissionAmountMinor as int?,
      completedByDriverId: identical(completedByDriverId, _notProvided)
          ? this.completedByDriverId
          : completedByDriverId as String?,
      completedAt: identical(completedAt, _notProvided)
          ? this.completedAt
          : completedAt as DateTime?,
    );
  }

  RideRequest transitionTo(RideRequestStatus newStatus) {
    RideStateMachine.validateTransition(from: status, to: newStatus);

    return RideRequest(
      id: id,
      clientRequestId: clientRequestId,
      passengerId: passengerId,
      pickup: pickup,
      pickupDisplayAddress: pickupDisplayAddress,
      pickupLatitude: pickupLatitude,
      pickupLongitude: pickupLongitude,
      destination: destination,
      destinationLatitude: destinationLatitude,
      destinationLongitude: destinationLongitude,
      passengers: passengers,
      hasLuggage: hasLuggage,
      requestedAt: requestedAt,
      waitingBoardEnteredAt: waitingBoardEnteredAt,
      status: newStatus,
      cancellationReason: cancellationReason,
      assignedDriverId: assignedDriverId,
      assignedVehicleId: assignedVehicleId,
      dispatchRound: dispatchRound,
      driverBonusMinor: driverBonusMinor,
      bonusDecision: bonusDecision,
      currency: currency,
      meterFareMinor: meterFareMinor,
      commissionRateBps: commissionRateBps,
      commissionAmountMinor: commissionAmountMinor,
      completedByDriverId: completedByDriverId,
      completedAt: completedAt,
    );
  }
}
