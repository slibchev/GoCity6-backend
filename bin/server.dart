import 'dart:async';
import 'dart:convert';

import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:shelf/shelf.dart';

import 'package:shelf/shelf_io.dart' as shelf_io;

import 'package:shelf_router/shelf_router.dart';

import 'package:gocity6_backend/server_bind_address.dart';
import 'package:gocity6_backend/admin_auth/admin_auth_routes.dart';
import 'package:gocity6_backend/admin_auth/admin_authentication_service.dart';
import 'package:gocity6_backend/admin_auth/admin_security.dart';
import 'package:gocity6_backend/admin_auth/argon2_admin_password_hasher.dart';
import 'package:gocity6_backend/admin_auth/postgres_admin_auth_repository.dart';

import 'package:gocity6_backend/ride/assigned_driver_info_service.dart';

import 'package:gocity6_backend/ride/in_memory_ride_request_repository.dart';

import 'package:gocity6_backend/ride/postgres_assigned_driver_info_repository.dart';

import 'package:gocity6_backend/ride/ride_lifecycle_service.dart';

import 'package:gocity6_backend/ride/ride_request.dart';
import 'package:gocity6_backend/ride/ride_request_status.dart';
import 'package:gocity6_backend/ride/ride_pickup_coordinates.dart';
import 'package:gocity6_backend/ride/ride_destination_coordinates.dart';
import 'package:gocity6_backend/ride/driver_ride_pickup_json.dart';
import 'package:gocity6_backend/ride/resolve_pickup_display_address.dart';
import 'package:gocity6_backend/ride/ride_submission_payload.dart';
import 'package:gocity6_backend/ride/waiting_board_status.dart';

import 'package:gocity6_backend/ride/ride_dispatch_service.dart';

import 'package:postgres/postgres.dart';

import 'package:gocity6_backend/ride/postgres_ride_request_repository.dart';
import 'package:gocity6_backend/ride/postgres_waiting_ride_expiration_repository.dart';
import 'package:gocity6_backend/ride/waiting_ride_expiration_service.dart';

import 'package:gocity6_backend/ride/ride_request_repository.dart';

import 'package:uuid/uuid.dart';

import 'package:gocity6_backend/dispatch/atomic_waiting_ride_acceptance_repository.dart';

import 'package:gocity6_backend/dispatch/postgres_atomic_waiting_ride_acceptance_repository.dart';

import 'package:gocity6_backend/dispatch/atomic_ride_reservation_repository.dart';

import 'package:gocity6_backend/dispatch/driver_shift_repository.dart';
import 'package:gocity6_backend/dispatch/driver_break_service.dart';
import 'package:gocity6_backend/dispatch/driver_break_route.dart';
import 'package:gocity6_backend/dispatch/driver_break_state_json.dart';

import 'package:gocity6_backend/dispatch/postgres_atomic_ride_reservation_repository.dart';
import 'package:gocity6_backend/dispatch/external_ride_session_repository.dart';
import 'package:gocity6_backend/dispatch/postgres_external_ride_session_repository.dart';

import 'package:gocity6_backend/dispatch/postgres_driver_shift_repository.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_break_repository.dart';
import 'package:gocity6_backend/dispatch/driver_assigned_vehicle_repository.dart';
import 'package:gocity6_backend/dispatch/driver_shift_start_service.dart';
import 'package:gocity6_backend/dispatch/driver_shift_end_service.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_assigned_vehicle_repository.dart';

import 'package:gocity6_backend/routing/google_route_estimator.dart';
import 'package:gocity6_backend/routing/google_reverse_geocode_api.dart';
import 'package:gocity6_backend/routing/google_reverse_geocoder.dart';
import 'package:gocity6_backend/routing/google_route_api.dart';

import 'package:gocity6_backend/routing/route_estimator.dart';
import 'package:gocity6_backend/auth/driver_authentication_service.dart';
import 'package:gocity6_backend/auth/driver_token_service.dart';
import 'package:gocity6_backend/auth/postgres_driver_auth_repository.dart';
import 'package:gocity6_backend/auth/passenger_authentication_service.dart';
import 'package:gocity6_backend/auth/passenger_request_identity.dart';
import 'package:gocity6_backend/auth/passenger_ride_access_policy.dart';
import 'package:gocity6_backend/auth/passenger_token_service.dart';
import 'package:gocity6_backend/auth/postgres_passenger_auth_repository.dart';
import 'package:gocity6_backend/auth/postgres_passenger_phone_policy_repository.dart';
import 'package:gocity6_backend/auth/passenger_phone_sms_auth_service.dart';
import 'package:gocity6_backend/auth/passenger_sms_verification_provider.dart';
import 'package:gocity6_backend/auth/postgres_passenger_sms_auth_repository.dart';
import 'package:gocity6_backend/auth/passenger_session_service.dart';
import 'package:gocity6_backend/auth/passenger_session_repository.dart';
import 'package:gocity6_backend/auth/postgres_passenger_session_repository.dart';
import 'package:gocity6_backend/dispatch/driver_state_service.dart';
import 'package:gocity6_backend/dispatch/driver_work_state_repository.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_work_state_repository.dart';
import 'package:gocity6_backend/dispatch/atomic_ride_offer_repository.dart';
import 'package:gocity6_backend/dispatch/driver_ride_offer_action_service.dart';
import 'package:gocity6_backend/dispatch/atomic_driver_offer_rejection_service.dart';
import 'package:gocity6_backend/dispatch/postgres_atomic_driver_offer_rejection_transaction_runner.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_offer_action_outbox_repository.dart';
import 'package:gocity6_backend/dispatch/driver_offer_action_outbox_worker.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_offer_action_outbox_worker_repository.dart';
import 'package:gocity6_backend/dispatch/automatic_dispatch_redispatch_executor.dart';
import 'package:gocity6_backend/dispatch/automatic_dispatch_redispatch_service.dart';
import 'package:gocity6_backend/dispatch/idempotent_automatic_redispatch_repository.dart';
import 'package:gocity6_backend/dispatch/driver_offer_status_route.dart';
import 'package:gocity6_backend/dispatch/driver_offer_status_service.dart';
import 'package:gocity6_backend/dispatch/postgres_atomic_ride_offer_repository.dart';
import 'package:gocity6_backend/dispatch/postgres_ride_offer_repository.dart';
import 'package:gocity6_backend/dispatch/ride_offer_repository.dart';
import 'package:gocity6_backend/dispatch/driver_live_location_repository.dart';
import 'package:gocity6_backend/dispatch/driver_live_location_service.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_live_location_repository.dart';
import 'package:gocity6_backend/dispatch/atomic_ride_bonus_decision_repository.dart';
import 'package:gocity6_backend/dispatch/postgres_atomic_ride_bonus_decision_repository.dart';
import 'package:gocity6_backend/dispatch/automatic_dispatch_exhaustion_service.dart';
import 'package:gocity6_backend/dispatch/automatic_dispatch_orchestrator.dart';
import 'package:gocity6_backend/dispatch/automatic_ride_submission_service.dart';
import 'package:gocity6_backend/dispatch/dispatch_candidate_service.dart';
import 'package:gocity6_backend/dispatch/automatic_dispatch_continuation_service.dart';
import 'package:gocity6_backend/dispatch/ride_offer_expiration_service.dart';
import 'package:gocity6_backend/dispatch/ride_offer_timeout_processor.dart';
import 'package:gocity6_backend/dispatch/postgres_ignored_offer_penalty_service.dart';
import 'package:gocity6_backend/dispatch/ride_offer.dart';
import 'package:gocity6_backend/dispatch/customer_bonus_decision_service.dart';
import 'package:gocity6_backend/dispatch/driver_dispatch_state_repository.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_dispatch_state_repository.dart';
import 'package:gocity6_backend/dispatch/driver_dispatch_policy_service.dart';
import 'package:gocity6_backend/dispatch/postgres_waiting_ride_redispatch_repository.dart';
import 'package:gocity6_backend/dispatch/waiting_board_redispatch_service.dart';
import 'package:gocity6_backend/dispatch/driver_live_location.dart';
import 'package:gocity6_backend/geography/district_matcher.dart';
import 'package:gocity6_backend/dispatch/driver_district_queue_service.dart';
import 'package:gocity6_backend/dispatch/postgres_driver_district_queue_repository.dart';

late final DistrictMatcher _districtMatcher;

Map<String, dynamic> _districtMatchJson({
  required String status,
  DistrictMatch? match,
  DateTime? gpsUpdatedAt,
}) {
  return {
    'status': status,
    'objectId': match?.district.objectId,
    'name': match?.district.name,
    'resolution': match?.resolution.name,
    'candidateObjectIds': match?.candidateObjectIds ?? const <int>[],
    if (gpsUpdatedAt != null)
      'gpsUpdatedAt': gpsUpdatedAt.toUtc().toIso8601String(),
  };
}

Map<String, dynamic> _pickupDistrictJson(RideRequest ride) {
  final latitude = ride.pickupLatitude;
  final longitude = ride.pickupLongitude;
  if (latitude == null && longitude == null) {
    return _districtMatchJson(status: 'coordinates_unavailable');
  }
  if (latitude == null || longitude == null) {
    return _districtMatchJson(status: 'invalid_coordinates');
  }

  try {
    final match = _districtMatcher.match(
      latitude: latitude,
      longitude: longitude,
    );
    if (match == null) {
      return _districtMatchJson(status: 'outside_coverage');
    }
    return _districtMatchJson(status: 'matched', match: match);
  } on ArgumentError {
    return _districtMatchJson(status: 'invalid_coordinates');
  }
}

Future<PassengerRequestIdentity> _passengerIdentityForRequest({
  required Request request,
  required PassengerAuthenticationService? authenticationService,
  required PassengerTokenService? tokenService,
}) {
  return resolvePassengerRequestIdentity(
    authorizationHeader: request.headers['authorization'],
    authenticationService: authenticationService,
    tokenService: tokenService,
  );
}

Response? _passengerIdentityError(PassengerRequestIdentity identity) {
  switch (identity.state) {
    case PassengerIdentityState.invalid:
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired Passenger token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    case PassengerIdentityState.unavailable:
      return Response(
        503,
        body: jsonEncode({'error': 'Passenger authentication is unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    case PassengerIdentityState.anonymous:
    case PassengerIdentityState.authenticated:
      return null;
  }
}

Response? _passengerRideAccessError({
  required RideRequest ride,
  required PassengerRequestIdentity identity,
}) {
  final access = passengerRideAccess(
    ridePassengerId: ride.passengerId,
    authenticatedPassengerId: identity.passenger?.id,
  );
  switch (access) {
    case PassengerRideAccess.allowed:
      return null;
    case PassengerRideAccess.authenticationRequired:
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    case PassengerRideAccess.notFound:
      return Response(
        404,
        body: jsonEncode({'error': 'Ride not found.'}),
        headers: {'Content-Type': 'application/json'},
      );
  }
}

Map<String, dynamic> _currentDriverDistrictJson({
  required DriverLiveLocation? location,
  required DateTime now,
}) {
  if (location == null) {
    return _districtMatchJson(status: 'gps_unavailable');
  }

  final age = now.toUtc().difference(location.updatedAt.toUtc());
  if (age.isNegative || age > DispatchCandidateService.defaultMaxLocationAge) {
    return _districtMatchJson(
      status: 'gps_stale',
      gpsUpdatedAt: location.updatedAt,
    );
  }

  try {
    final match = _districtMatcher.match(
      latitude: location.latitude,
      longitude: location.longitude,
    );
    if (match == null) {
      return _districtMatchJson(
        status: 'outside_coverage',
        gpsUpdatedAt: location.updatedAt,
      );
    }
    return _districtMatchJson(
      status: 'matched',
      match: match,
      gpsUpdatedAt: location.updatedAt,
    );
  } on ArgumentError {
    return _districtMatchJson(
      status: 'invalid_coordinates',
      gpsUpdatedAt: location.updatedAt,
    );
  }
}

Future<Map<String, dynamic>> rideRequestToJson(
  RideRequest ride, {

  AssignedDriverInfoService? assignedDriverInfoService,
  bool includeWaitingBoardStatus = true,
}) async {
  final driverInfo = await assignedDriverInfoService?.findForRide(ride);

  return {
    'id': ride.id,

    'pickup': ride.pickup,

    'pickupDistrict': _pickupDistrictJson(ride),

    'destination': ride.destination,

    'passengers': ride.passengers,

    'hasLuggage': ride.hasLuggage,

    'requestedAt': ride.requestedAt.toUtc().toIso8601String(),

    'status': ride.status.name,

    if (includeWaitingBoardStatus) ...waitingBoardStatusJson(ride),

    'dispatchRound': ride.dispatchRound,

    'driverBonusMinor': ride.driverBonusMinor,

    'bonusDecision': ride.bonusDecision.databaseValue,

    'assignedDriverId': ride.assignedDriverId,

    'assignedVehicleId': ride.assignedVehicleId,

    'driverInfo': driverInfo?.toJson(),

    'currency': ride.currency,

    'meterFareMinor': ride.meterFareMinor,

    'commissionRateBps': ride.commissionRateBps,

    'commissionAmountMinor': ride.commissionAmountMinor,

    'completedByDriverId': ride.completedByDriverId,

    'completedAt': ride.completedAt?.toUtc().toIso8601String(),
  };
}

Future<Map<String, dynamic>> driverRideRequestToJson(
  RideRequest ride, {
  AssignedDriverInfoService? assignedDriverInfoService,
}) async {
  return {
    ...await rideRequestToJson(
      ride,
      assignedDriverInfoService: assignedDriverInfoService,
      includeWaitingBoardStatus: false,
    ),
    ...driverRidePickupJson(ride),
  };
}

const corsResponseHeaders = {
  'Access-Control-Allow-Origin': '*',

  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',

  'Access-Control-Allow-Headers': 'Origin, Content-Type, Accept, Authorization',
};

Middleware corsMiddleware() {
  return createMiddleware(
    requestHandler: (request) {
      if (request.method == 'OPTIONS') {
        return Response.ok('', headers: corsResponseHeaders);
      }

      return null;
    },

    responseHandler: (response) {
      return response.change(headers: corsResponseHeaders);
    },
  );
}

Future<List<Map<String, String>>> autocompletePlaces(
  String input,

  String apiKey, {

  String? sessionToken,
}) async {
  final response = await http.post(
    Uri.parse('https://places.googleapis.com/v1/places:autocomplete'),

    headers: {
      'Content-Type': 'application/json; charset=utf-8',

      'X-Goog-Api-Key': apiKey,

      'X-Goog-FieldMask':
          'suggestions.placePrediction.placeId,'
          'suggestions.placePrediction.text.text',
    },

    body: jsonEncode({
      'input': input,

      'includedRegionCodes': ['bg'],

      'languageCode': 'bg',

      if (sessionToken != null && sessionToken.isNotEmpty)
        'sessionToken': sessionToken,
    }),
  );

  if (response.statusCode != 200) {
    throw Exception(
      'Places autocomplete failed with status '
      '${response.statusCode}.',
    );
  }

  final data = jsonDecode(response.body) as Map<String, dynamic>;

  final suggestions = data['suggestions'] as List<dynamic>? ?? <dynamic>[];

  final results = <Map<String, String>>[];

  for (final suggestion in suggestions) {
    final prediction =
        (suggestion as Map<String, dynamic>)['placePrediction']
            as Map<String, dynamic>?;

    if (prediction == null) {
      continue;
    }

    final placeId = prediction['placeId'] as String?;

    final textData = prediction['text'] as Map<String, dynamic>?;

    final text = textData?['text'] as String?;

    if (placeId != null && text != null) {
      results.add({'placeId': placeId, 'text': text});
    }
  }

  return results;
}

void main(List<String> args) async {
  final apiKey = Platform.environment['GOOGLE_MAPS_API_KEY'];

  if (apiKey == null || apiKey.isEmpty) {
    stderr.writeln('GOOGLE_MAPS_API_KEY is not configured.');

    exit(1);
  }

  _districtMatcher = await DistrictMatcher.loadApproved();

  final router = Router();
  final routeApi = GoogleRouteApi(apiKey: apiKey);
  final reverseGeocoder = GoogleReverseGeocoder(apiKey: apiKey);
  final reverseGeocodeApi = GoogleReverseGeocodeApi(geocoder: reverseGeocoder);

  final rideStorage = Platform.environment['CITY6_RIDE_STORAGE'] ?? 'memory';

  late final RideRequestRepository rideRepository;
  DriverAuthenticationService? driverAuthenticationService;
  DriverTokenService? driverTokenService;
  PassengerAuthenticationService? passengerAuthenticationService;
  PassengerTokenService? passengerTokenService;
  PassengerPhoneSmsAuthService? passengerPhoneSmsAuthService;
  PassengerSessionService? passengerSessionService;
  PostgresPassengerSessionRepository? passengerSessionRepository;
  DriverAssignedVehicleRepository? driverAssignedVehicleRepository;
  DriverShiftStartService? driverShiftStartService;
  DriverShiftEndService? driverShiftEndService;
  DriverStateService? driverStateService;
  DriverWorkStateRepository? driverWorkStateRepository;
  RideOfferRepository? rideOfferRepository;
  AtomicRideOfferRepository? atomicRideOfferRepository;
  AtomicRideBonusDecisionRepository? rideBonusDecisionRepository;
  AutomaticRideSubmissionService? automaticRideSubmissionService;
  CustomerBonusDecisionService? customerBonusDecisionService;
  RideOfferTimeoutProcessor? rideOfferTimeoutProcessor;
  WaitingRideExpirationService? waitingRideExpirationService;
  WaitingBoardRedispatchService? waitingBoardRedispatchService;
  DriverRideOfferActionService? driverRideOfferActionService;
  DriverOfferStatusService? driverOfferStatusService;
  DriverLiveLocationRepository? driverLiveLocationRepository;
  DriverDispatchStateRepository? driverDispatchStateRepository;
  DriverDispatchPolicyService? driverDispatchPolicyService;
  PostgresIgnoredOfferPenaltyService? ignoredOfferPenaltyService;
  DriverLiveLocationService? driverLiveLocationService;
  DriverDistrictQueueService? driverDistrictQueueService;
  DriverOfferActionOutboxWorker? dispatchContinuationOutboxWorker;

  AssignedDriverInfoService? assignedDriverInfoService;

  AtomicWaitingRideAcceptanceRepository? waitingRideAcceptanceRepository;

  DriverShiftRepository? driverShiftRepository;
  DriverBreakService? driverBreakService;

  AtomicRideReservationRepository? rideReservationRepository;

  ExternalRideSessionRepository? externalRideSessionRepository;

  RouteEstimator? routeEstimator;
  GoogleReverseGeocoder? pickupReverseGeocoder;

  late final Pool databasePool;
  AdminSecurityConfiguration? adminSecurityConfiguration;
  AdminAuthenticationService? adminAuthenticationService;

  if (rideStorage == 'postgres') {
    final databasePassword = Platform.environment['CITY6_DB_PASSWORD'];

    if (databasePassword == null || databasePassword.isEmpty) {
      throw StateError(
        'CITY6_DB_PASSWORD is required when '
        'CITY6_RIDE_STORAGE=postgres.',
      );
    }

    final configuredDatabasePort = int.tryParse(
      Platform.environment['CITY6_DB_PORT'] ?? '5432',
    );
    if (configuredDatabasePort == null ||
        configuredDatabasePort < 1 ||
        configuredDatabasePort > 65535) {
      throw StateError('CITY6_DB_PORT must be a valid TCP port.');
    }
    final databaseName = Platform.environment['CITY6_DB_NAME'] ?? 'city6';
    databasePool = Pool.withEndpoints([
      Endpoint(
        host: 'localhost',

        port: configuredDatabasePort,

        database: databaseName,

        username: Platform.environment['CITY6_DB_USER'] ?? 'city6_app',

        password: databasePassword,
      ),
    ], settings: PoolSettings(sslMode: SslMode.disable, maxConnectionCount: 5));

    await databasePool.execute('SELECT 1');

    waitingRideExpirationService = WaitingRideExpirationService(
      repository: PostgresWaitingRideExpirationRepository(
        database: databasePool,
      ),
    );

    rideRepository = PostgresRideRequestRepository(
      database: databasePool,
      districtMatcher: _districtMatcher,
    );

    assignedDriverInfoService = AssignedDriverInfoService(
      repository: PostgresAssignedDriverInfoRepository(database: databasePool),
    );

    waitingRideAcceptanceRepository =
        PostgresAtomicWaitingRideAcceptanceRepository(database: databasePool);

    driverShiftRepository = PostgresDriverShiftRepository(
      database: databasePool,
    );
    driverBreakService = DriverBreakService(
      repository: PostgresDriverBreakRepository(database: databasePool),
    );
    driverWorkStateRepository = PostgresDriverWorkStateRepository(
      database: databasePool,
    );
    driverLiveLocationRepository = PostgresDriverLiveLocationRepository(
      database: databasePool,
    );
    driverDispatchStateRepository = PostgresDriverDispatchStateRepository(
      database: databasePool,
    );
    driverDistrictQueueService = DriverDistrictQueueService(
      districtMatcher: _districtMatcher,
      repository: PostgresDriverDistrictQueueRepository(database: databasePool),
      shiftRepository: driverShiftRepository,
      liveLocationRepository: driverLiveLocationRepository,
      dispatchStateRepository: driverDispatchStateRepository,
    );
    final postgresRideOfferRepository = PostgresRideOfferRepository(
      database: databasePool,
    );
    rideOfferRepository = postgresRideOfferRepository;
    driverOfferStatusService = DriverOfferStatusService(
      repository: postgresRideOfferRepository,
    );

    atomicRideOfferRepository = PostgresAtomicRideOfferRepository(
      database: databasePool,
    );
    rideBonusDecisionRepository = PostgresAtomicRideBonusDecisionRepository(
      database: databasePool,
    );
    driverAssignedVehicleRepository = PostgresDriverAssignedVehicleRepository(
      database: databasePool,
    );

    rideReservationRepository = PostgresAtomicRideReservationRepository(
      database: databasePool,
    );

    externalRideSessionRepository = PostgresExternalRideSessionRepository(
      database: databasePool,
    );

    routeEstimator = GoogleRouteEstimator(apiKey: apiKey);
    pickupReverseGeocoder = reverseGeocoder;
    final driverJwtSecret = Platform.environment['CITY6_DRIVER_JWT_SECRET'];

    if (driverJwtSecret == null || driverJwtSecret.isEmpty) {
      throw StateError(
        'CITY6_DRIVER_JWT_SECRET is required when '
        'CITY6_RIDE_STORAGE=postgres.',
      );
    }

    driverAuthenticationService = DriverAuthenticationService(
      repository: PostgresDriverAuthRepository(database: databasePool),
    );

    driverTokenService = DriverTokenService(secret: driverJwtSecret);
    final passengerPhonePolicyRepository =
        PostgresPassengerPhonePolicyRepository(database: databasePool);
    final refreshSecret =
        Platform.environment['CITY6_PASSENGER_REFRESH_SECRET'];
    if (refreshSecret == null || refreshSecret.length < 32) {
      throw StateError(
        'CITY6_PASSENGER_REFRESH_SECRET must contain at least 32 characters.',
      );
    }
    passengerSessionRepository = PostgresPassengerSessionRepository(
      database: databasePool,
    );
    passengerAuthenticationService = PassengerAuthenticationService(
      repository: PostgresPassengerAuthRepository(database: databasePool),
      phoneRestrictionChecker: passengerPhonePolicyRepository,
      inactivityChecker: passengerSessionRepository,
      sessionChecker: passengerSessionRepository,
    );
    passengerTokenService = PassengerTokenService(
      secret: derivePassengerTokenSecret(driverJwtSecret),
    );
    passengerSessionService = PassengerSessionService(
      repository: passengerSessionRepository,
      tokenService: passengerTokenService,
      refreshSecret: refreshSecret,
    );

    final smsRateLimitSecret =
        Platform.environment['CITY6_PHONE_RATE_LIMIT_SECRET'];
    final smsMockSecret = Platform.environment['CITY6_TEST_SMS_MOCK_SECRET'];
    final smsProviderMode = Platform.environment['CITY6_SMS_PROVIDER'];
    SmsVerificationProvider? smsProvider;
    if (smsProviderMode == 'mock' &&
        databaseName == 'city6_test' &&
        configuredDatabasePort == 5433 &&
        smsRateLimitSecret != null &&
        smsRateLimitSecret.length >= 32 &&
        smsMockSecret != null &&
        smsMockSecret.length >= 32) {
      // The test adapter is restricted to the isolated test database and port.
      smsProvider = MockVerifyProvider(mockSecret: smsMockSecret);
    } else if (smsProviderMode == null || smsProviderMode == 'twilio') {
      final apiKeySid = Platform.environment['TWILIO_API_KEY_SID'];
      final apiKeySecret = Platform.environment['TWILIO_API_KEY_SECRET'];
      final serviceSid = Platform.environment['TWILIO_VERIFY_SERVICE_SID'];
      if (apiKeySid != null &&
          apiKeySecret != null &&
          serviceSid != null &&
          smsRateLimitSecret != null &&
          smsRateLimitSecret.length >= 32) {
        smsProvider = TwilioVerifyProvider(
          apiKeySid: apiKeySid,
          apiKeySecret: apiKeySecret,
          verifyServiceSid: serviceSid,
        );
      }
    }
    if (smsProvider != null && smsRateLimitSecret != null) {
      passengerPhoneSmsAuthService = PassengerPhoneSmsAuthService(
        repository: PostgresPassengerSmsAuthRepository(
          database: databasePool,
          rateLimitSecret: smsRateLimitSecret,
        ),
        provider: smsProvider,
        rateLimitSecret: smsRateLimitSecret,
      );
    }

    try {
      final configuration = AdminSecurityConfiguration.fromEnvironment(
        Platform.environment,
      );
      final adminRepository = PostgresAdminAuthRepository(
        database: databasePool,
      );
      if (!await adminRepository.isSchemaReady()) {
        throw StateError('Admin authentication schema is unavailable.');
      }
      adminAuthenticationService = await AdminAuthenticationService.create(
        repository: adminRepository,
        passwordHasher: Argon2AdminPasswordHasher(),
        csrfSecret: configuration.csrfSecret,
      );
      adminSecurityConfiguration = configuration;
      print('Admin authentication security: configured.');
    } on Object {
      // Admin configuration is deliberately isolated from legacy endpoints.
      // Keep the Admin namespace disabled and never log configuration values.
      print('Admin authentication security: unavailable; Admin API disabled.');
    }

    print('Ride storage: PostgreSQL');
  } else if (rideStorage == 'memory') {
    rideRepository = InMemoryRideRequestRepository();

    print('Ride storage: in-memory');
  } else {
    throw StateError('Unsupported CITY6_RIDE_STORAGE: $rideStorage');
  }

  final rideLifecycleService = RideLifecycleService(repository: rideRepository);

  final rideDispatchService = RideDispatchService(
    repository: rideRepository,

    waitingRideAcceptanceRepository: waitingRideAcceptanceRepository,

    driverShiftRepository: driverShiftRepository,

    rideReservationRepository: rideReservationRepository,

    routeEstimator: routeEstimator,

    workStateRepository: driverWorkStateRepository,

    liveLocationRepository: driverLiveLocationRepository,

    externalRideSessionRepository: externalRideSessionRepository,
  );

  const uuid = Uuid();
  final shiftRepository = driverShiftRepository;
  final assignedVehicleRepository = driverAssignedVehicleRepository;

  if (shiftRepository != null && assignedVehicleRepository != null) {
    driverShiftStartService = DriverShiftStartService(
      shiftRepository: shiftRepository,
      assignedVehicleRepository: assignedVehicleRepository,
      shiftIdFactory: () => uuid.v4(),
      now: () => DateTime.now().toUtc(),
    );
  }
  final workStateRepository = driverWorkStateRepository;

  if (workStateRepository != null) {
    driverStateService = DriverStateService(repository: workStateRepository);
  }
  final liveLocationRepository = driverLiveLocationRepository;
  final dispatchStateRepository = driverDispatchStateRepository;

  if (liveLocationRepository != null) {
    driverLiveLocationService = DriverLiveLocationService(
      repository: liveLocationRepository,
    );
  }
  final offerRepository = rideOfferRepository;
  final atomicOfferRepository = atomicRideOfferRepository;
  final bonusDecisionRepository = rideBonusDecisionRepository;
  final estimator = routeEstimator;

  if (shiftRepository != null &&
      liveLocationRepository != null &&
      dispatchStateRepository != null &&
      estimator != null &&
      offerRepository != null &&
      atomicOfferRepository != null &&
      bonusDecisionRepository != null) {
    final candidateService = DispatchCandidateService(
      shiftRepository: shiftRepository,
      liveLocationRepository: liveLocationRepository,
      dispatchStateRepository: dispatchStateRepository,
      routeEstimator: estimator,
    );

    final dispatchOrchestrator = AutomaticDispatchOrchestrator(
      candidateService: candidateService,
      offerRepository: offerRepository,
      atomicOfferRepository: atomicOfferRepository,
      districtMatcher: _districtMatcher,
      findDistrictCandidates: driverDistrictQueueService?.findAvailableDrivers,
      currentTime: () => DateTime.now().toUtc(),
    );

    final waitingRideRedispatchRepository =
        PostgresWaitingRideRedispatchRepository(database: databasePool);
    waitingBoardRedispatchService = WaitingBoardRedispatchService(
      rideRepository: waitingRideRedispatchRepository,
      candidateService: candidateService,
      dispatchOrchestrator: dispatchOrchestrator,
      offerIdFactory: () => uuid.v4(),
      now: () => DateTime.now().toUtc(),
    );

    final exhaustionService = AutomaticDispatchExhaustionService(
      bonusDecisionRepository: bonusDecisionRepository,
    );
    final continuationService = AutomaticDispatchContinuationService(
      rideRepository: rideRepository,
      offerRepository: offerRepository,
      dispatchOrchestrator: dispatchOrchestrator,
      exhaustionService: exhaustionService,
      offerIdFactory: () => uuid.v4(),
      now: () => DateTime.now().toUtc(),
    );

    Future<RideOffer?> continueDispatchOrWaitingBoard({
      required String rideId,
    }) async {
      final ride = await rideRepository.findById(rideId);

      if (ride?.status == RideRequestStatus.waitingForVehicle) {
        final offers = await waitingBoardRedispatchService
            ?.dispatchAvailableWaiters();
        return offers == null || offers.isEmpty ? null : offers.first;
      }

      return continuationService.continueRide(rideId: rideId);
    }

    driverDispatchPolicyService = DriverDispatchPolicyService(
      repository: dispatchStateRepository,
    );

    final actionOutboxRepository = PostgresDriverOfferActionOutboxRepository();
    ignoredOfferPenaltyService = PostgresIgnoredOfferPenaltyService(
      database: databasePool,
    );
    final atomicRejectionService = AtomicDriverOfferRejectionService(
      transactionRunner: PostgresAtomicDriverOfferRejectionTransactionRunner(
        database: databasePool,
        dispatchStateRepository:
            dispatchStateRepository as PostgresDriverDispatchStateRepository,
        outboxRepository: actionOutboxRepository,
      ),
    );
    final redispatchOfferRepository =
        atomicOfferRepository as IdempotentAutomaticRedispatchOfferRepository;
    final redispatchService = AutomaticDispatchRedispatchService(
      rideRepository: rideRepository,
      dispatchOrchestrator: dispatchOrchestrator,
      redispatchOfferRepository: redispatchOfferRepository,
      offerRepository: offerRepository,
      exhaustionService: exhaustionService,
      dispatchWaitingBoard: () async {
        await waitingBoardRedispatchService?.dispatchAvailableWaiters();
      },
      offerIdFactory: () => uuid.v4(),
      now: () => DateTime.now().toUtc(),
    );
    dispatchContinuationOutboxWorker = DriverOfferActionOutboxWorker(
      repository: PostgresDriverOfferActionOutboxWorkerRepository(
        database: databasePool,
      ),
      executor: AutomaticDispatchRedispatchExecutor(
        offerRepository: offerRepository,
        redispatchService: redispatchService,
        settleTimedOutOffer: (offerId) => ignoredOfferPenaltyService!
            .recordIgnoredOffer(offerId: offerId, now: DateTime.now().toUtc()),
        dispatchWaitingBoard: () async {
          await waitingBoardRedispatchService?.dispatchAvailableWaiters();
        },
      ),
      // Keep temporary failures recoverable with bounded backoff for the
      // practical lifetime of the service; permanent invariants still move
      // to needs_review.
      maxAttempts: 2147483647,
    );

    Future<void> processOutboxAction({required String actionId}) async {
      await dispatchContinuationOutboxWorker!.runAction(actionId);
    }

    if (driverShiftRepository != null) {
      driverShiftEndService = DriverShiftEndService(
        shiftRepository: driverShiftRepository,
        dispatchPolicyService: driverDispatchPolicyService,
        now: () => DateTime.now().toUtc(),
      );
    }
    driverRideOfferActionService = DriverRideOfferActionService(
      offerRepository: offerRepository,
      atomicOfferRepository: atomicOfferRepository,
      rideRepository: rideRepository,
      dispatchPolicyService: driverDispatchPolicyService,
      continueRide: continueDispatchOrWaitingBoard,
      atomicRejectionService: atomicRejectionService,
      processOutboxAction: processOutboxAction,
    );
    customerBonusDecisionService = CustomerBonusDecisionService(
      bonusDecisionRepository: bonusDecisionRepository,
      continueRide: continuationService.continueRide,
    );

    final expirationService = RideOfferExpirationService(
      offerRepository: offerRepository,
      atomicOfferRepository: atomicOfferRepository,
    );

    rideOfferTimeoutProcessor = RideOfferTimeoutProcessor(
      expireDueOffers: expirationService.expireDueOffers,
      continueRide: continueDispatchOrWaitingBoard,
      recordIgnoredOffer:
          ({required RideOffer offer, required DateTime now}) async {
            await ignoredOfferPenaltyService!.recordIgnoredOffer(
              offerId: offer.id,
              now: now,
            );
          },
      processOutboxAction: processOutboxAction,
    );

    automaticRideSubmissionService = AutomaticRideSubmissionService(
      lifecycleService: rideLifecycleService,
      rideRepository: rideRepository,
      dispatchOrchestrator: dispatchOrchestrator,
      exhaustionService: exhaustionService,
      offerIdFactory: () => uuid.v4(),
      now: () => DateTime.now().toUtc(),
      redispatchWaitingRides: () async {
        await waitingBoardRedispatchService?.dispatchAvailableWaiters();
      },
      processDispatchOutboxAction: processOutboxAction,
      findOfferForDispatchAction:
          redispatchOfferRepository.findOfferByRedispatchActionId,
    );
  }

  if (automaticRideSubmissionService != null) {
    print('Automatic ride submission: enabled');
  }
  if (rideOfferTimeoutProcessor != null) {
    print('Ride offer timeout processor: enabled');
  }
  if (customerBonusDecisionService != null) {
    print('Customer bonus decision service: enabled');
  }
  router.post('/rides/<rideId>/bonus/accept', (
    Request request,
    String rideId,
  ) async {
    final bonusService = customerBonusDecisionService;

    if (bonusService == null) {
      return Response(
        503,
        body: jsonEncode({
          'error': 'Customer bonus decision service is unavailable.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final identity = await _passengerIdentityForRequest(
        request: request,
        authenticationService: passengerAuthenticationService,
        tokenService: passengerTokenService,
      );
      final identityError = _passengerIdentityError(identity);
      if (identityError != null) {
        return identityError;
      }
      final currentRide = await rideLifecycleService.getRide(rideId);
      final accessError = _passengerRideAccessError(
        ride: currentRide,
        identity: identity,
      );
      if (accessError != null) {
        return accessError;
      }

      await bonusService.accept(rideId: rideId);

      final ride = await rideLifecycleService.getRide(rideId);

      return Response.ok(
        jsonEncode(
          await rideRequestToJson(
            ride,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),
        headers: {'Content-Type': 'application/json'},
      );
    } on AtomicRideBonusDecisionConflictException catch (error) {
      if (error.conflict == AtomicRideBonusDecisionConflict.rideNotFound) {
        return Response(
          404,
          body: jsonEncode({'error': 'Ride not found.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      return Response(
        409,
        body: jsonEncode({'error': 'Ride bonus cannot be accepted.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleNotFoundException {
      return Response(
        404,
        body: jsonEncode({'error': 'Ride not found.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Ride bonus accept error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Ride bonus acceptance failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });
  router.post('/rides/<rideId>/bonus/decline', (
    Request request,
    String rideId,
  ) async {
    final bonusService = customerBonusDecisionService;

    if (bonusService == null) {
      return Response(
        503,
        body: jsonEncode({
          'error': 'Customer bonus decision service is unavailable.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final identity = await _passengerIdentityForRequest(
        request: request,
        authenticationService: passengerAuthenticationService,
        tokenService: passengerTokenService,
      );
      final identityError = _passengerIdentityError(identity);
      if (identityError != null) {
        return identityError;
      }
      final currentRide = await rideLifecycleService.getRide(rideId);
      final accessError = _passengerRideAccessError(
        ride: currentRide,
        identity: identity,
      );
      if (accessError != null) {
        return accessError;
      }

      await bonusService.decline(rideId: rideId);

      final ride = await rideLifecycleService.getRide(rideId);

      return Response.ok(
        jsonEncode(
          await rideRequestToJson(
            ride,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),
        headers: {'Content-Type': 'application/json'},
      );
    } on AtomicRideBonusDecisionConflictException catch (error) {
      if (error.conflict == AtomicRideBonusDecisionConflict.rideNotFound) {
        return Response(
          404,
          body: jsonEncode({'error': 'Ride not found.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      return Response(
        409,
        body: jsonEncode({'error': 'Ride bonus cannot be declined.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleNotFoundException {
      return Response(
        404,
        body: jsonEncode({'error': 'Ride not found.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Ride bonus decline error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Ride bonus decline failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.get('/', (Request request) {
    return Response.ok('GoCity6 backend is running');
  });
  router.post('/driver/login', (Request request) async {
    try {
      final authService = driverAuthenticationService;
      final tokenService = driverTokenService;

      if (authService == null || tokenService == null) {
        return Response(
          503,
          body: jsonEncode({'error': 'Driver authentication is unavailable.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final decodedBody = jsonDecode(await request.readAsString());

      if (decodedBody is! Map<String, dynamic>) {
        return Response(
          400,
          body: jsonEncode({'error': 'Request body must be a JSON object.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final username = decodedBody['username'];
      final password = decodedBody['password'];

      if (username is! String ||
          username.trim().isEmpty ||
          password is! String ||
          password.isEmpty) {
        return Response(
          400,
          body: jsonEncode({'error': 'Username and password are required.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final driver = await authService.authenticate(
        username: username,
        password: password,
      );

      if (driver == null) {
        return Response(
          401,
          body: jsonEncode({'error': 'Invalid username or password.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final token = tokenService.createToken(
        driverId: driver.id,
        username: driver.username,
      );

      return Response.ok(
        jsonEncode({
          'token': token,
          'driver': {
            'id': driver.id,
            'username': driver.username,
            'firstName': driver.firstName,
            'lastName': driver.lastName,
            'phone': driver.phone,
          },
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Driver login error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Driver login failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });
  router.post('/passenger/login', (Request request) async {
    try {
      final authService = passengerAuthenticationService;
      final tokenService = passengerTokenService;
      if (authService == null || tokenService == null) {
        return Response(
          503,
          body: jsonEncode({
            'error': 'Passenger authentication is unavailable.',
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final decodedBody = jsonDecode(await request.readAsString());
      if (decodedBody is! Map<String, dynamic>) {
        return Response(
          400,
          body: jsonEncode({'error': 'Request body must be a JSON object.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final username = decodedBody['username'];
      final password = decodedBody['password'];
      if (username is! String ||
          username.trim().isEmpty ||
          password is! String ||
          password.isEmpty) {
        return Response(
          400,
          body: jsonEncode({'error': 'Username and password are required.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final passenger = await authService.authenticate(
        username: username,
        password: password,
      );
      if (passenger == null) {
        return Response(
          401,
          body: jsonEncode({'error': 'Invalid username or password.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final sessions = passengerSessionService;
      if (sessions != null) {
        try {
          final tokens = await sessions.createSession(passenger: passenger);
          return Response.ok(
            jsonEncode(tokens.toJson()),
            headers: {
              'Content-Type': 'application/json',
              'Cache-Control': 'no-store',
            },
          );
        } on PassengerSessionException {
          return Response(
            401,
            body: jsonEncode({'error': 'Invalid username or password.'}),
            headers: {'Content-Type': 'application/json'},
          );
        }
      }

      return Response.ok(
        jsonEncode({
          'token': tokenService.createToken(
            passengerId: passenger.id,
            username: passenger.username,
          ),
          'tokenType': 'Bearer',
          'expiresInSeconds': tokenService.tokenLifetime.inSeconds,
          'passenger': {'id': passenger.id, 'username': passenger.username},
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (_) {
      // Do not log request bodies, passwords, token values, or hashes.
      return Response.internalServerError(
        body: jsonEncode({'error': 'Passenger login failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.get('/passenger/session', (Request request) async {
    try {
      final identity = await _passengerIdentityForRequest(
        request: request,
        authenticationService: passengerAuthenticationService,
        tokenService: passengerTokenService,
      );
      final errorResponse = _passengerIdentityError(identity);
      if (errorResponse != null) {
        return errorResponse;
      }

      final passenger = identity.passenger;
      if (passenger == null) {
        return Response(
          401,
          body: jsonEncode({'error': 'Authentication required.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      return Response.ok(
        jsonEncode({
          'authenticated': true,
          'passenger': {
            'id': passenger.id,
            'username': passenger.username,
            if (passenger.authMethod == 'phone') 'authMethod': 'phone',
          },
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (_) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Passenger session could not be checked.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.post('/passenger/session/refresh', (Request request) async {
    final sessions = passengerSessionService;
    if (sessions == null) {
      return Response(
        503,
        body: jsonEncode({
          'error': 'Passenger session renewal is unavailable.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }
    try {
      final decoded = jsonDecode(await request.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['refreshToken'] is! String ||
          decoded['refreshRequestId'] is! String) {
        return Response(
          400,
          body: jsonEncode({
            'error': 'refreshToken and refreshRequestId are required.',
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }
      final tokens = await sessions.refresh(
        refreshToken: decoded['refreshToken'] as String,
        refreshRequestId: decoded['refreshRequestId'] as String,
      );
      if (tokens == null) {
        return Response(
          401,
          body: jsonEncode({'error': 'Invalid or expired Passenger session.'}),
          headers: {
            'Content-Type': 'application/json',
            'Cache-Control': 'no-store',
          },
        );
      }
      return Response.ok(
        jsonEncode(tokens.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'no-store',
        },
      );
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (_) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Passenger session renewal failed.'}),
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'no-store',
        },
      );
    }
  });

  router.post('/passenger/session/logout', (Request request) async {
    final sessions = passengerSessionService;
    if (sessions == null) {
      return Response(
        503,
        body: jsonEncode({
          'error': 'Passenger session service is unavailable.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }
    try {
      final decoded = jsonDecode(await request.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['refreshToken'] is! String) {
        return Response(
          400,
          body: jsonEncode({'error': 'refreshToken is required.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }
      await sessions.logout(refreshToken: decoded['refreshToken'] as String);
      return Response.ok(
        jsonEncode({'loggedOut': true}),
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'no-store',
        },
      );
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (_) {
      return Response.internalServerError(
        body: jsonEncode({'error': 'Passenger logout failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.post('/passenger/session/activity', (Request request) async {
    final sessions = passengerSessionService;
    if (sessions == null) {
      return Response(
        503,
        body: jsonEncode({
          'error': 'Passenger session service is unavailable.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }
    try {
      final identity = await _passengerIdentityForRequest(
        request: request,
        authenticationService: passengerAuthenticationService,
        tokenService: passengerTokenService,
      );
      final identityError = _passengerIdentityError(identity);
      if (identityError != null) return identityError;
      final passenger = identity.passenger;
      if (passenger == null) {
        return Response(
          401,
          body: jsonEncode({'error': 'Authentication required.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }
      final decoded = jsonDecode(await request.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['eventId'] is! String ||
          decoded['activityType'] is! String) {
        return Response(
          400,
          body: jsonEncode({'error': 'eventId and activityType are required.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }
      final result = await sessions.recordActivity(
        passengerId: passenger.id,
        sessionId: passenger.sessionId,
        eventId: decoded['eventId'] as String,
        activityType: decoded['activityType'] as String,
      );
      switch (result) {
        case PassengerActivityResult.recorded:
        case PassengerActivityResult.duplicate:
          return Response.ok(
            jsonEncode({
              'recorded': true,
              'duplicate': result == PassengerActivityResult.duplicate,
            }),
            headers: {
              'Content-Type': 'application/json',
              'Cache-Control': 'no-store',
            },
          );
        case PassengerActivityResult.invalid:
          return Response(
            400,
            body: jsonEncode({'error': 'Invalid activity event.'}),
            headers: {'Content-Type': 'application/json'},
          );
        case PassengerActivityResult.inactive:
        case PassengerActivityResult.restricted:
          return Response(
            401,
            body: jsonEncode({'error': 'Passenger session is inactive.'}),
            headers: {'Content-Type': 'application/json'},
          );
      }
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (_) {
      return Response.internalServerError(
        body: jsonEncode({
          'error': 'Passenger activity could not be recorded.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  String smsClientAddress(Request request) {
    final connectionInfo = request.context['shelf.io.connection_info'];
    if (connectionInfo is HttpConnectionInfo) {
      return connectionInfo.remoteAddress.address;
    }
    // Never trust caller-supplied forwarded headers as the rate-limit identity.
    return 'unknown';
  }

  Response smsUnavailableResponse() => Response(
    503,
    body: jsonEncode({'error': 'Phone verification is unavailable.'}),
    headers: {'Content-Type': 'application/json'},
  );

  Response smsErrorResponse(PassengerPhoneSmsException error) {
    final (status, code) = switch (error.error) {
      PassengerPhoneSmsError.invalidPhone => (400, 'invalid_phone'),
      PassengerPhoneSmsError.rateLimited => (429, 'rate_limited'),
      PassengerPhoneSmsError.providerUnavailable => (503, 'sms_unavailable'),
      PassengerPhoneSmsError.challengeNotFound => (
        401,
        'invalid_code_or_expired',
      ),
      PassengerPhoneSmsError.invalidCode => (401, 'invalid_code_or_expired'),
      PassengerPhoneSmsError.verificationUnavailable => (
        503,
        'verification_unavailable',
      ),
    };
    return Response(
      status,
      body: jsonEncode({'error': code}),
      headers: {'Content-Type': 'application/json'},
    );
  }

  router.post('/passenger/phone-verifications', (Request request) async {
    final service = passengerPhoneSmsAuthService;
    if (service == null) return smsUnavailableResponse();
    try {
      final decoded = jsonDecode(await request.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['phoneNumber'] is! String) {
        return Response(
          400,
          body: jsonEncode({'error': 'phoneNumber is required.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }
      final result = await service.requestCode(
        phoneNumber: decoded['phoneNumber'] as String,
        ipAddress: smsClientAddress(request),
      );
      return Response(
        202,
        body: jsonEncode(result.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'no-store',
        },
      );
    } on PassengerPhoneSmsException catch (error) {
      return smsErrorResponse(error);
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (_) {
      return smsUnavailableResponse();
    }
  });

  router.post('/passenger/phone-verifications/<challengeId>/resend', (
    Request request,
    String challengeId,
  ) async {
    final service = passengerPhoneSmsAuthService;
    if (service == null) return smsUnavailableResponse();
    try {
      final result = await service.resendCode(
        challengeId: challengeId,
        ipAddress: smsClientAddress(request),
      );
      return Response(
        202,
        body: jsonEncode(result.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'no-store',
        },
      );
    } on PassengerPhoneSmsException catch (error) {
      return smsErrorResponse(error);
    } catch (_) {
      return smsUnavailableResponse();
    }
  });

  router.post('/passenger/phone-verifications/<challengeId>/verify', (
    Request request,
    String challengeId,
  ) async {
    final service = passengerPhoneSmsAuthService;
    final sessions = passengerSessionService;
    if (service == null || sessions == null) {
      return smsUnavailableResponse();
    }
    try {
      final decoded = jsonDecode(await request.readAsString());
      if (decoded is! Map<String, dynamic> || decoded['code'] is! String) {
        return Response(
          400,
          body: jsonEncode({'error': 'code is required.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }
      final identity = await service.verifyCode(
        challengeId: challengeId,
        code: decoded['code'] as String,
        ipAddress: smsClientAddress(request),
      );
      final tokens = await sessions.createSession(
        passenger: AuthenticatedPassenger(
          id: identity.passengerId,
          username: identity.username,
          authMethod: 'phone',
        ),
      );
      return Response.ok(
        jsonEncode(tokens.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'no-store',
        },
      );
    } on PassengerPhoneSmsException catch (error) {
      return smsErrorResponse(error);
    } on PassengerSessionException {
      return Response(
        401,
        body: jsonEncode({'error': 'Passenger session is inactive.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (_) {
      return smsUnavailableResponse();
    }
  });

  router.post('/driver/shift/start', (Request request) async {
    final tokenService = driverTokenService;
    final shiftStartService = driverShiftStartService;

    if (tokenService == null || shiftStartService == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver shift service is unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final shift = await shiftStartService.start(
        driverId: tokenPayload.driverId,
      );
      await driverDispatchPolicyService?.recordShiftStarted(
        driverId: tokenPayload.driverId,
        startedAt: shift.startedAt,
      );
      await waitingBoardRedispatchService?.dispatchAvailableWaiters();

      return Response.ok(
        jsonEncode({
          'shift': {
            'id': shift.id,
            'driverId': shift.driverId,
            'vehicleId': shift.vehicleId,
            'startedAt': shift.startedAt.toUtc().toIso8601String(),
            'availability': shift.queueState.availability.name,
          },
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } on DriverShiftStartException catch (error) {
      switch (error.failure) {
        case DriverShiftStartFailure.noAssignedVehicle:
          return Response(
            409,
            body: jsonEncode({
              'code': 'noAssignedVehicle',
              'error': 'Driver has no assigned vehicle.',
            }),
            headers: {'Content-Type': 'application/json'},
          );

        case DriverShiftStartFailure.assignedVehicleInactive:
          return Response(
            409,
            body: jsonEncode({
              'code': 'assignedVehicleInactive',
              'error': 'Assigned vehicle is inactive.',
            }),
            headers: {'Content-Type': 'application/json'},
          );
      }
    } catch (error) {
      print('Driver shift start error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Driver shift could not be started.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });
  router.post('/driver/shift/end', (Request request) async {
    final tokenService = driverTokenService;
    final shiftEndService = driverShiftEndService;

    if (tokenService == null || shiftEndService == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver shift service is unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final endedAt = await shiftEndService.end(
        driverId: tokenPayload.driverId,
      );

      return Response.ok(
        jsonEncode({'endedAt': endedAt.toIso8601String()}),
        headers: {'Content-Type': 'application/json'},
      );
    } on DriverShiftEndException catch (error) {
      switch (error.failure) {
        case DriverShiftEndFailure.noActiveShift:
          return Response(
            409,
            body: jsonEncode({
              'code': 'noActiveShift',
              'error': 'Driver has no active shift.',
            }),
            headers: {'Content-Type': 'application/json'},
          );
        case DriverShiftEndFailure.pendingBreakScheduled:
          return Response(
            409,
            body: jsonEncode({
              'code': 'breakScheduled',
              'error': 'Cancel the scheduled break before ending the shift.',
            }),
            headers: {'Content-Type': 'application/json'},
          );
        case DriverShiftEndFailure.activeRide:
          return Response(
            409,
            body: jsonEncode({
              'code': 'activeRide',
              'error': 'Driver has an active ride.',
            }),
            headers: {'Content-Type': 'application/json'},
          );
      }
    } catch (error) {
      print('Driver shift end error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Driver shift could not be ended.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  registerDriverBreakRoutes(
    router,
    tokenService: driverTokenService,
    breakService: driverBreakService,
  );

  router.post('/rides', (Request request) async {
    try {
      final decodedBody = jsonDecode(await request.readAsString());

      if (decodedBody is! Map<String, dynamic>) {
        return Response(
          400,

          body: jsonEncode({'error': 'Request body must be a JSON object.'}),

          headers: {'Content-Type': 'application/json'},
        );
      }

      final passengerIdentity = await _passengerIdentityForRequest(
        request: request,
        authenticationService: passengerAuthenticationService,
        tokenService: passengerTokenService,
      );
      final passengerIdentityError = _passengerIdentityError(passengerIdentity);
      if (passengerIdentityError != null) {
        return passengerIdentityError;
      }

      final pickup = decodedBody['pickup'];

      final destination = decodedBody['destination'];

      final passengers = decodedBody['passengers'];

      final hasLuggage = decodedBody['hasLuggage'];

      final clientRequestId = decodedBody['clientRequestId'];

      late final RidePickupCoordinates? pickupCoordinates;
      try {
        pickupCoordinates = RidePickupCoordinates.parseJson(decodedBody);
      } on InvalidRidePickupCoordinatesException {
        return Response(
          400,
          body: jsonEncode({
            'error': 'pickupLatitude and pickupLongitude must be a valid WGS84 pair.',
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      late final RideDestinationCoordinates? destinationCoordinates;
      try {
        destinationCoordinates = RideDestinationCoordinates.parseJson(
          decodedBody,
        );
      } on InvalidRideDestinationCoordinatesException {
        return Response(
          400,
          body: jsonEncode({
            'error': 'destinationLatitude and destinationLongitude must be a valid WGS84 pair.',
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      if (pickup is! String ||
          pickup.trim().isEmpty ||
          destination is! String ||
          destination.trim().isEmpty) {
        return Response(
          400,

          body: jsonEncode({'error': 'Pickup and destination are required.'}),

          headers: {'Content-Type': 'application/json'},
        );
      }

      if (pickupCoordinates == null &&
          isCurrentLocationPickupLabel(pickup.trim())) {
        return Response(
          400,
          body: jsonEncode({
            'error':
                'GPS coordinates are required for current-location pickup.',
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      if (passengers is! int || passengers < 1) {
        return Response(
          400,

          body: jsonEncode({'error': 'Passengers must be a positive integer.'}),

          headers: {'Content-Type': 'application/json'},
        );
      }

      if (hasLuggage != null && hasLuggage is! bool) {
        return Response(
          400,

          body: jsonEncode({'error': 'hasLuggage must be a boolean.'}),

          headers: {'Content-Type': 'application/json'},
        );
      }

      if (clientRequestId != null &&
          (clientRequestId is! String ||
              !RegExp(
                r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
              ).hasMatch(clientRequestId))) {
        return Response(
          400,
          body: jsonEncode({'error': 'Invalid clientRequestId.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      if (clientRequestId is String) {
        final existing = await rideRepository.findByClientRequestId(
          clientRequestId,
        );

        if (existing != null) {
          final accessError = _passengerRideAccessError(
            ride: existing,
            identity: passengerIdentity,
          );
          if (accessError != null) {
            return accessError;
          }

          if (!rideSubmissionMatchesExisting(
            existing: existing,
            pickup: pickup.trim(),
            destination: destination.trim(),
            passengers: passengers,
            hasLuggage: hasLuggage ?? false,
            pickupLatitude: pickupCoordinates?.latitude,
            pickupLongitude: pickupCoordinates?.longitude,
            destinationLatitude: destinationCoordinates?.latitude,
            destinationLongitude: destinationCoordinates?.longitude,
          )) {
            return Response(
              409,
              body: jsonEncode({
                'error': 'Client request ID already used for another ride.',
              }),
              headers: {'Content-Type': 'application/json'},
            );
          }

          return Response(
            201,
            body: jsonEncode(
              await rideRequestToJson(
                existing,
                assignedDriverInfoService: assignedDriverInfoService,
              ),
            ),
            headers: {'Content-Type': 'application/json'},
          );
        }
      }
      final ride = RideRequest(
        id: uuid.v4(),

        clientRequestId: clientRequestId as String?,

        passengerId: passengerIdentity.passenger?.id,

        pickup: pickup.trim(),

        pickupDisplayAddress: await resolvePickupDisplayAddress(
          pickup: pickup.trim(),
          coordinates: pickupCoordinates,
          reverseGeocode: pickupReverseGeocoder?.resolve,
        ),

        pickupLatitude: pickupCoordinates?.latitude,

        pickupLongitude: pickupCoordinates?.longitude,

        destination: destination.trim(),

        destinationLatitude: destinationCoordinates?.latitude,

        destinationLongitude: destinationCoordinates?.longitude,

        passengers: passengers,

        hasLuggage: hasLuggage as bool? ?? false,

        requestedAt: DateTime.now().toUtc(),
      );

      final automaticSubmissionService = automaticRideSubmissionService;

      late final RideRequest submittedRide;

      try {
        submittedRide = automaticSubmissionService == null
            ? await rideLifecycleService.submitRide(ride)
            : (await automaticSubmissionService.submit(ride)).ride;
      } on UniqueViolationException catch (error) {
        if (error.constraintName != 'rides_client_request_id_unique_idx' ||
            clientRequestId is! String) {
          rethrow;
        }

        final existing = await rideRepository.findByClientRequestId(
          clientRequestId,
        );

        if (existing == null) {
          rethrow;
        }

        final accessError = _passengerRideAccessError(
          ride: existing,
          identity: passengerIdentity,
        );
        if (accessError != null) {
          return accessError;
        }

        if (!rideSubmissionMatchesExisting(
          existing: existing,
          pickup: ride.pickup,
          destination: ride.destination,
          passengers: ride.passengers,
          hasLuggage: ride.hasLuggage,
          pickupLatitude: ride.pickupLatitude,
          pickupLongitude: ride.pickupLongitude,
          destinationLatitude: ride.destinationLatitude,
          destinationLongitude: ride.destinationLongitude,
        )) {
          return Response(
            409,
            body: jsonEncode({
              'error': 'Client request ID already used for another ride.',
            }),
            headers: {'Content-Type': 'application/json'},
          );
        }

        return Response(
          201,
          body: jsonEncode(
            await rideRequestToJson(
              existing,
              assignedDriverInfoService: assignedDriverInfoService,
            ),
          ),
          headers: {'Content-Type': 'application/json'},
        );
      }

      return Response(
        201,

        body: jsonEncode(
          await rideRequestToJson(
            submittedRide,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),

        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return Response(
        400,

        body: jsonEncode({'error': 'Invalid JSON body.'}),

        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Create ride error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Ride creation failed.'}),

        headers: {'Content-Type': 'application/json'},
      );
    }
  });
  router.post('/driver/location', (Request request) async {
    final tokenService = driverTokenService;
    final locationService = driverLiveLocationService;

    if (tokenService == null || locationService == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver location service is unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final decodedBody = jsonDecode(await request.readAsString());

      if (decodedBody is! Map<String, dynamic>) {
        return Response(
          400,
          body: jsonEncode({'error': 'Request body must be a JSON object.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final latitude = decodedBody['latitude'];
      final longitude = decodedBody['longitude'];
      final gpsFixAt = parseDriverGpsFixTimestamp(decodedBody['gpsFixAt']);

      if (latitude is! num || longitude is! num) {
        return Response(
          400,
          body: jsonEncode({
            'error': 'Latitude and longitude must be numbers.',
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final locationUpdatedAt = DateTime.now().toUtc();
      final location = await locationService.update(
        driverId: tokenPayload.driverId,
        latitude: latitude.toDouble(),
        longitude: longitude.toDouble(),
        now: locationUpdatedAt,
      );
      final districtMatch = _districtMatcher.match(
        latitude: location.latitude,
        longitude: location.longitude,
      );
      final locationWithGpsFix = DriverLiveLocation(
        driverId: location.driverId,
        latitude: location.latitude,
        longitude: location.longitude,
        updatedAt: location.updatedAt,
        gpsFixAt: gpsFixAt,
      );
      await driverDistrictQueueService?.observeLocation(
        location: locationWithGpsFix,
        match: districtMatch,
      );

      return Response.ok(
        jsonEncode({
          'latitude': location.latitude,
          'longitude': location.longitude,
          'updatedAt': location.updatedAt.toUtc().toIso8601String(),
          'currentDistrict': _currentDriverDistrictJson(
            location: location,
            now: locationUpdatedAt,
          ),
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on ArgumentError {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid driver location.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on StateError {
      return Response(
        409,
        body: jsonEncode({'error': 'Driver must have an active shift.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Driver location update error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Driver location update failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.get('/driver/rides/waiting', (Request request) async {
    final tokenService = driverTokenService;
    final shiftRepository = driverShiftRepository;

    if (tokenService == null || shiftRepository == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver service unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final activeShift = await shiftRepository.findActiveByDriverId(
        tokenPayload.driverId,
      );

      if (activeShift == null) {
        return Response(
          409,
          body: jsonEncode({'error': 'No active driver shift.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final waitingRides = await rideRepository.findWaitingForVehicle();
      final selectionAssessments = await rideDispatchService.assessWaitingRides(
        driverId: tokenPayload.driverId,
        rides: waitingRides,
        now: DateTime.now().toUtc(),
      );
      final ridesJson = <Map<String, dynamic>>[];
      for (var index = 0; index < waitingRides.length; index++) {
        final rideJson = await driverRideRequestToJson(
          waitingRides[index],
          assignedDriverInfoService: assignedDriverInfoService,
        );
        rideJson.addAll(selectionAssessments[index].toJson());
        ridesJson.add(rideJson);
      }

      return Response.ok(
        jsonEncode({'rides': ridesJson}),
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': 'no-store',
        },
      );
    } catch (error) {
      print('Waiting rides error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Could not load waiting rides.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.get('/driver/state', (Request request) async {
    final tokenService = driverTokenService;
    final stateService = driverStateService;
    final liveLocationRepository = driverLiveLocationRepository;
    final dispatchStateRepo = driverDispatchStateRepository;

    if (liveLocationRepository != null) {
      driverLiveLocationService = DriverLiveLocationService(
        repository: liveLocationRepository,
      );
    }

    if (tokenService == null || stateService == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver state service is unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final state = await stateService.load(driverId: tokenPayload.driverId);
      final dispatchState = await dispatchStateRepo?.findByDriverId(
        tokenPayload.driverId,
      );

      final shift = state.activeShift;
      final pendingOffer = state.pendingOffer;
      final currentRide = state.currentRide;
      final reservedRide = state.reservedRide;
      final currentLocation = await driverLiveLocationService?.get(
        driverId: tokenPayload.driverId,
      );
      final now = DateTime.now().toUtc();

      return Response.ok(
        jsonEncode({
          'isWorking': state.isWorking,
          'currentDistrict': _currentDriverDistrictJson(
            location: currentLocation,
            now: now,
          ),
          'dispatchState': {
            'consecutiveRejects': dispatchState?.consecutiveRejects ?? 0,
            'penaltyLevel': dispatchState?.penaltyLevel ?? 0,
            'dispatchBlockedUntil': dispatchState?.dispatchBlockedUntil
                ?.toUtc()
                .toIso8601String(),
            'penaltyResetEligibleAt': dispatchState?.penaltyResetEligibleAt
                ?.toUtc()
                .toIso8601String(),
          },
          'shift': shift == null
              ? null
              : {
                  'id': shift.id,
                  'driverId': shift.driverId,
                  'vehicleId': shift.vehicleId,
                  'startedAt': shift.startedAt.toUtc().toIso8601String(),
                  'queue': {
                    'availability': shift.queueState.availability.name,
                    'queuePrioritySince': shift.queueState.queuePrioritySince
                        .toUtc()
                        .toIso8601String(),
                    'shortBreaksUsed': shift.queueState.shortBreaksUsed,
                    'breakStartedAt': shift.queueState.breakStartedAt
                        ?.toUtc()
                        .toIso8601String(),
                    'hasPendingOffer': shift.queueState.hasPendingOffer,
                    'break': driverBreakStateJson(shift.queueState, now: now),
                    'pendingBreak': pendingDriverBreakStateJson(
                      kind: state.snapshot.pendingBreakKind,
                      requestId: state.snapshot.pendingBreakRequestId,
                      requestedAt: state.snapshot.pendingBreakRequestedAt,
                    ),
                  },
                },
          'pendingOffer': pendingOffer == null
              ? null
              : {
                  'id': pendingOffer.offer.id,
                  'rideId': pendingOffer.offer.rideId,
                  'driverId': pendingOffer.offer.driverId,
                  'vehicleId': pendingOffer.offer.vehicleId,
                  'etaSeconds': pendingOffer.offer.etaSeconds,
                  'distanceMeters': pendingOffer.offer.distanceMeters,
                  'dispatchRound': pendingOffer.offer.dispatchRound,
                  'bonusMinor': pendingOffer.offer.bonusMinor,
                  'offeredAt': pendingOffer.offer.offeredAt
                      .toUtc()
                      .toIso8601String(),
                  'expiresAt': pendingOffer.offer.expiresAt
                      .toUtc()
                      .toIso8601String(),
                  'status': pendingOffer.offer.status.name,
                  'ride': await driverRideRequestToJson(
                    pendingOffer.ride,
                    assignedDriverInfoService: assignedDriverInfoService,
                  ),
                },
          'currentRide': currentRide == null
              ? null
              : await driverRideRequestToJson(
                  currentRide,
                  assignedDriverInfoService: assignedDriverInfoService,
                ),
          'reservedRide': reservedRide == null
              ? null
              : await driverRideRequestToJson(
                  reservedRide,
                  assignedDriverInfoService: assignedDriverInfoService,
                ),
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Driver state error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Driver state could not be loaded.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.post('/driver/offers/<offerId>/displayed', (
    Request request,
    String offerId,
  ) async {
    final tokenService = driverTokenService;
    final offerRepository = rideOfferRepository;

    if (tokenService == null || offerRepository == null) {
      return Response(
        503,
        body: jsonEncode({
          'error': 'Driver offer display service is unavailable.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final driverId = tokenPayload.driverId;
      final now = DateTime.now().toUtc();

      final recorded = await offerRepository.markDisplayed(
        offerId: offerId,
        driverId: driverId,
        displayedAt: now,
      );

      // A repeated acknowledgement is considered successful
      // only when the offer already belongs to this driver
      // and a display timestamp was previously recorded.
      if (!recorded) {
        final existing = await offerRepository.findById(offerId);

        if (existing == null || existing.driverId != driverId) {
          return Response(
            404,
            body: jsonEncode({'error': 'Offer not found.'}),
            headers: {'Content-Type': 'application/json'},
          );
        }

        if (existing.displayedAt == null) {
          return Response(
            409,
            body: jsonEncode({'error': 'Offer cannot be acknowledged.'}),
            headers: {'Content-Type': 'application/json'},
          );
        }
      }

      final offer = await offerRepository.findById(offerId);

      if (offer == null || offer.driverId != driverId) {
        return Response(
          404,
          body: jsonEncode({'error': 'Offer not found.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      return Response.ok(
        jsonEncode({
          'offerId': offer.id,
          'displayedAt': offer.displayedAt?.toUtc().toIso8601String(),
          'acknowledged': true,
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Driver offer display acknowledgement error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Offer display acknowledgement failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.post('/driver/offers/<offerId>/accept', (
    Request request,
    String offerId,
  ) async {
    final tokenService = driverTokenService;
    final actionService = driverRideOfferActionService;

    if (tokenService == null || actionService == null) {
      return Response(
        503,
        body: jsonEncode({
          'error': 'Driver offer action service is unavailable.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final offer = await actionService.accept(
        driverId: tokenPayload.driverId,
        offerId: offerId,
        now: DateTime.now().toUtc(),
      );

      return Response.ok(
        jsonEncode({
          'id': offer.id,
          'rideId': offer.rideId,
          'status': offer.status.name,
          'resolvedAt': offer.resolvedAt?.toUtc().toIso8601String(),
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } on DriverRideOfferActionException {
      return Response(
        404,
        body: jsonEncode({'error': 'Offer not found.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on AtomicRideOfferConflictException {
      return Response(
        409,
        body: jsonEncode({'error': 'Offer cannot be accepted.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Driver offer accept error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Offer acceptance failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });
  router.post('/driver/offers/<offerId>/reject', (
    Request request,
    String offerId,
  ) async {
    final tokenService = driverTokenService;
    final actionService = driverRideOfferActionService;

    if (tokenService == null || actionService == null) {
      return Response(
        503,
        body: jsonEncode({
          'error': 'Driver offer action service is unavailable.',
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final offer = await actionService.reject(
        driverId: tokenPayload.driverId,
        offerId: offerId,
        now: DateTime.now().toUtc(),
      );

      return Response.ok(
        jsonEncode({
          'id': offer.id,
          'rideId': offer.rideId,
          'status': offer.status.name,
          'resolvedAt': offer.resolvedAt?.toUtc().toIso8601String(),
        }),
        headers: {'Content-Type': 'application/json'},
      );
    } on DriverRideOfferActionException {
      return Response(
        404,
        body: jsonEncode({'error': 'Offer not found.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on AtomicRideOfferConflictException {
      return Response(
        409,
        body: jsonEncode({'error': 'Offer cannot be rejected.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Driver offer reject error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Offer rejection failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.get('/rides/<rideId>', (Request request, String rideId) async {
    try {
      final identity = await _passengerIdentityForRequest(
        request: request,
        authenticationService: passengerAuthenticationService,
        tokenService: passengerTokenService,
      );
      final identityError = _passengerIdentityError(identity);
      if (identityError != null) {
        return identityError;
      }

      final ride = await rideLifecycleService.getRide(rideId);
      final accessError = _passengerRideAccessError(
        ride: ride,
        identity: identity,
      );
      if (accessError != null) {
        return accessError;
      }

      return Response.ok(
        jsonEncode(
          await rideRequestToJson(
            ride,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),

        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleNotFoundException {
      return Response(
        404,

        body: jsonEncode({'error': 'Ride not found.'}),

        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Get ride error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to load ride.'}),

        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.post('/rides/<rideId>/cancel', (Request request, String rideId) async {
    try {
      final identity = await _passengerIdentityForRequest(
        request: request,
        authenticationService: passengerAuthenticationService,
        tokenService: passengerTokenService,
      );
      final identityError = _passengerIdentityError(identity);
      if (identityError != null) {
        return identityError;
      }

      final currentRide = await rideLifecycleService.getRide(rideId);
      final accessError = _passengerRideAccessError(
        ride: currentRide,
        identity: identity,
      );
      if (accessError != null) {
        return accessError;
      }

      final cancelledRide = await rideLifecycleService.cancelRide(rideId);

      return Response.ok(
        jsonEncode(
          await rideRequestToJson(
            cancelledRide,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),

        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleNotFoundException {
      return Response(
        404,

        body: jsonEncode({'error': 'Ride not found.'}),

        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleConflictException {
      return Response(
        409,

        body: jsonEncode({'error': 'Ride cannot be cancelled.'}),

        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Cancel ride error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Ride cancellation failed.'}),

        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.post('/rides/<rideId>/select', (Request request, String rideId) async {
    final tokenService = driverTokenService;

    if (tokenService == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver authentication unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final decodedBody = jsonDecode(await request.readAsString());

      if (decodedBody is! Map<String, dynamic>) {
        return Response(
          400,

          body: jsonEncode({'error': 'Request body must be a JSON object.'}),

          headers: {'Content-Type': 'application/json'},
        );
      }

      final driverId = tokenPayload.driverId;

      final shiftRepository = driverShiftRepository;

      if (shiftRepository == null) {
        return Response(
          503,
          body: jsonEncode({'error': 'Driver shift service unavailable.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final activeShift = await shiftRepository.findActiveByDriverId(driverId);

      if (activeShift == null) {
        return Response(
          409,
          body: jsonEncode({'error': 'No active driver shift.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final vehicleId = activeShift.vehicleId;

      final driverLatitude = decodedBody['driverLatitude'];

      final driverLongitude = decodedBody['driverLongitude'];

      if (driverLatitude != null && driverLatitude is! num) {
        return Response(
          400,

          body: jsonEncode({'error': 'driverLatitude must be a number.'}),

          headers: {'Content-Type': 'application/json'},
        );
      }

      if (driverLongitude != null && driverLongitude is! num) {
        return Response(
          400,

          body: jsonEncode({'error': 'driverLongitude must be a number.'}),

          headers: {'Content-Type': 'application/json'},
        );
      }

      if ((driverLatitude == null) != (driverLongitude == null)) {
        return Response(
          400,

          body: jsonEncode({
            'error':
                'driverLatitude and driverLongitude must be provided together.',
          }),

          headers: {'Content-Type': 'application/json'},
        );
      }

      final selectedRide = await rideDispatchService.selectWaitingRide(
        rideId: rideId,

        driverId: driverId.trim(),

        vehicleId: vehicleId.trim(),

        driverLatitude: (driverLatitude as num?)?.toDouble(),

        driverLongitude: (driverLongitude as num?)?.toDouble(),

        reservationId: uuid.v4(),

        now: DateTime.now().toUtc(),
      );

      return Response.ok(
        jsonEncode(
          await driverRideRequestToJson(
            selectedRide,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),

        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return Response(
        400,

        body: jsonEncode({'error': 'Invalid JSON body.'}),

        headers: {'Content-Type': 'application/json'},
      );
    } on RideDispatchInputException catch (error) {
      final locationUnavailable =
          error.conflict == RideDispatchInputConflict.driverLocationUnavailable;
      return Response(
        locationUnavailable ? 409 : 400,

        body: jsonEncode({
          'error': locationUnavailable
              ? 'Current driver location is unavailable or stale.'
              : 'Current driver location is required for reservation.',
        }),

        headers: {'Content-Type': 'application/json'},
      );
    } on RideNotFoundException {
      return Response(
        404,

        body: jsonEncode({'error': 'Ride not found.'}),

        headers: {'Content-Type': 'application/json'},
      );
    } on RideDispatchConflictException {
      return Response(
        409,

        body: jsonEncode({'error': 'Ride cannot be selected.'}),

        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Select ride error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Ride selection failed.'}),

        headers: {'Content-Type': 'application/json'},
      );
    }
  });
  router.post('/driver/rides/<rideId>/arriving', (
    Request request,
    String rideId,
  ) async {
    final tokenService = driverTokenService;

    if (tokenService == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver authentication is unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final updatedRide = await rideLifecycleService.markDriverArriving(
        rideId: rideId,
        driverId: tokenPayload.driverId,
      );

      return Response.ok(
        jsonEncode(
          await driverRideRequestToJson(
            updatedRide,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),
        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleNotFoundException {
      return Response(
        404,
        body: jsonEncode({'error': 'Ride not found.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleConflictException {
      return Response(
        409,
        body: jsonEncode({'error': 'Ride cannot move to driverArriving.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Driver arriving error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to update ride.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.post('/driver/rides/<rideId>/start', (
    Request request,
    String rideId,
  ) async {
    final tokenService = driverTokenService;

    if (tokenService == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver authentication is unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final updatedRide = await rideLifecycleService.startRide(
        rideId: rideId,
        driverId: tokenPayload.driverId,
      );

      return Response.ok(
        jsonEncode(
          await driverRideRequestToJson(
            updatedRide,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),
        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleNotFoundException {
      return Response(
        404,
        body: jsonEncode({'error': 'Ride not found.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleConflictException {
      return Response(
        409,
        body: jsonEncode({'error': 'Ride cannot be started.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Start ride error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Failed to start ride.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  router.post('/driver/rides/<rideId>/complete', (
    Request request,
    String rideId,
  ) async {
    final tokenService = driverTokenService;

    if (tokenService == null) {
      return Response(
        503,
        body: jsonEncode({'error': 'Driver authentication is unavailable.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final authorization = request.headers['authorization'];

    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return Response(
        401,
        body: jsonEncode({'error': 'Authentication required.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    final token = authorization.substring(7).trim();
    final tokenPayload = tokenService.verifyToken(token);

    if (tokenPayload == null) {
      return Response(
        401,
        body: jsonEncode({'error': 'Invalid or expired token.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final decodedBody = jsonDecode(await request.readAsString());

      if (decodedBody is! Map<String, dynamic>) {
        return Response(
          400,
          body: jsonEncode({'error': 'Request body must be a JSON object.'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final meterFareMinor = decodedBody['meterFareMinor'];

      if (meterFareMinor is! int || meterFareMinor <= 0) {
        return Response(
          400,
          body: jsonEncode({
            'error': 'meterFareMinor must be a positive integer.',
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final completedRide = await rideLifecycleService.completeRide(
        rideId: rideId,
        driverId: tokenPayload.driverId,
        meterFareMinor: meterFareMinor,
      );
      await driverDispatchPolicyService?.recordCompletedRide(
        driverId: tokenPayload.driverId,
      );
      await waitingBoardRedispatchService?.dispatchAvailableWaiters();

      return Response.ok(
        jsonEncode(
          await driverRideRequestToJson(
            completedRide,
            assignedDriverInfoService: assignedDriverInfoService,
          ),
        ),
        headers: {'Content-Type': 'application/json'},
      );
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({'error': 'Invalid JSON body.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleNotFoundException {
      return Response(
        404,
        body: jsonEncode({'error': 'Ride not found.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } on RideLifecycleConflictException {
      return Response(
        409,
        body: jsonEncode({'error': 'Ride cannot be completed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Complete ride error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Ride completion failed.'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  });
  router.post('/route', routeApi.handle);
  router.post('/places/reverse-geocode', reverseGeocodeApi.handle);

  router.post('/places/autocomplete', (Request request) async {
    try {
      final body =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;

      final input = body['input'] as String?;

      final sessionToken = body['sessionToken'] as String?;

      if (input == null || input.trim().isEmpty) {
        return Response(
          400,

          body: jsonEncode({'error': 'Input is required.'}),

          headers: {'Content-Type': 'application/json'},
        );
      }

      final suggestions = await autocompletePlaces(
        input.trim(),

        apiKey,

        sessionToken: sessionToken,
      );

      return Response.ok(
        jsonEncode({'suggestions': suggestions}),

        headers: {'Content-Type': 'application/json'},
      );
    } catch (error) {
      print('Places autocomplete error: $error');

      return Response.internalServerError(
        body: jsonEncode({'error': 'Places autocomplete failed.'}),

        headers: {'Content-Type': 'application/json'},
      );
    }
  });

  registerDriverOfferStatusRoute(
    router,
    tokenService: driverTokenService,
    statusService: driverOfferStatusService,
  );

  final legacyHandler = Pipeline()
      .addMiddleware(logRequests())
      .addMiddleware(corsMiddleware())
      .addHandler(router.call);
  final adminHandler = createAdminAuthHandler(
    service: adminAuthenticationService,
    configuration: adminSecurityConfiguration,
  );
  FutureOr<Response> handler(Request request) {
    final path = request.url.path;
    final isAdminNamespace =
        path == 'admin/v1' ||
        path == '/admin/v1' ||
        path.startsWith('admin/v1/') ||
        path.startsWith('/admin/v1/');
    return isAdminNamespace ? adminHandler(request) : legacyHandler(request);
  }

  final port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8080;
  final bindAddress = serverBindAddress(
    Platform.environment['CITY6_BIND_ADDRESS'],
  );
  final penaltyRecoveryService = ignoredOfferPenaltyService;

  if (penaltyRecoveryService != null) {
    final recoveredCount = await penaltyRecoveryService
        .recoverUnprocessedIgnoredOffers(now: DateTime.now().toUtc());

    print('Recovered ignored offer penalties: $recoveredCount');
  }

  final rideRepositoryForRecovery = rideRepository;
  if (rideRepositoryForRecovery is PostgresRideRequestRepository) {
    final recoveredDispatches = await rideRepositoryForRecovery
        .recoverPendingDispatchEvents();
    print('Recovered pending ride dispatch events: $recoveredDispatches');
  }

  final passengerLifecycleRepository = passengerSessionRepository;
  if (passengerLifecycleRepository != null) {
    try {
      final count = await passengerLifecycleRepository.deactivateDuePassengers(
        now: DateTime.now().toUtc(),
        batchSize: 500,
      );
      print('Inactive Passenger profiles deactivated: $count');
    } catch (error, stackTrace) {
      print('Passenger inactivity startup scan failed: $error');
      print(stackTrace);
    }
  }

  final continuationWorker = dispatchContinuationOutboxWorker;
  final server = await shelf_io.serve(handler, bindAddress, port);

  print('Server listening on port ${server.port}');
  final timeoutProcessor = rideOfferTimeoutProcessor;
  final waitingBoardService = waitingBoardRedispatchService;
  final rideExpirationService = waitingRideExpirationService;
  if (continuationWorker != null) {
    print('Dispatch continuation outbox worker: started');
  }

  if (rideExpirationService != null) {
    try {
      final result = await rideExpirationService.processDueRides();
      if (result.didWork) {
        print(
          'Waiting rides expired: ${result.cancelledRideCount}; '
          'pending offers invalidated: ${result.expiredOfferCount}; '
          'outbox jobs moved to review: ${result.settledOutboxCount}.',
        );
      }
    } catch (error, stackTrace) {
      print('Waiting-ride expiration recovery failed: $error');
      print(stackTrace);
    }
  }

  if (waitingBoardService != null) {
    try {
      final offers = await waitingBoardService.dispatchAvailableWaiters();

      if (offers.isNotEmpty) {
        print('Recovered waiting-board offers: ${offers.length}');
      }
    } catch (error, stackTrace) {
      print('Waiting-board recovery failed: $error');
      print(stackTrace);
    }
  }

  if (timeoutProcessor != null ||
      waitingBoardService != null ||
      rideExpirationService != null ||
      continuationWorker != null ||
      passengerLifecycleRepository != null) {
    var scanRunning = false;
    var lastWaitingBoardScanAt = DateTime.now().toUtc();
    var lastPassengerCleanupAt = DateTime.now().toUtc();

    Timer.periodic(const Duration(seconds: 1), (_) async {
      if (scanRunning) {
        return;
      }

      scanRunning = true;

      try {
        final now = DateTime.now().toUtc();
        if (passengerLifecycleRepository != null &&
            now.difference(lastPassengerCleanupAt) >=
                const Duration(minutes: 5)) {
          lastPassengerCleanupAt = now;
          try {
            final count = await passengerLifecycleRepository
                .deactivateDuePassengers(now: now, batchSize: 500);
            if (count > 0) {
              print('Inactive Passenger profiles deactivated: $count');
            }
          } catch (error, stackTrace) {
            print('Passenger inactivity scan failed: $error');
            print(stackTrace);
          }
        }
        if (rideExpirationService != null) {
          try {
            final result = await rideExpirationService.processDueRides();
            if (result.didWork) {
              print(
                'Waiting rides expired: ${result.cancelledRideCount}; '
                'pending offers invalidated: ${result.expiredOfferCount}; '
                'outbox jobs moved to review: ${result.settledOutboxCount}.',
              );
            }
          } catch (error, stackTrace) {
            print('Waiting-ride expiration scan failed: $error');
            print(stackTrace);
          }
        }

        final expiredOffers = timeoutProcessor == null
            ? const <RideOffer>[]
            : await timeoutProcessor.process(now: now);
        if (expiredOffers.isNotEmpty) {
          print('Expired ride offers processed: ${expiredOffers.length}');
        }

        if (continuationWorker != null) {
          final result = await continuationWorker.runOnce();
          if (result.disposition !=
              DriverOfferActionOutboxWorkerDisposition.idle) {
            print('Dispatch continuation outbox: ${result.disposition.name}.');
          }
        }

        if (waitingBoardService != null &&
            now.difference(lastWaitingBoardScanAt) >=
                const Duration(seconds: 10)) {
          lastWaitingBoardScanAt = now;
          await waitingBoardService.dispatchAvailableWaiters(at: now);
        }
      } catch (error, stackTrace) {
        print('Ride offer or waiting-board scan failed: $error');
        print(stackTrace);
      } finally {
        scanRunning = false;
      }
    });

    print('Ride offer and waiting-board scanners: started');
  }
}
