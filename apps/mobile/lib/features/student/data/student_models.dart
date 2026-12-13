/// Typed read models for the Student endpoints (api-contract §3–4).
/// Shapes mirror the API exactly; nothing is invented client-side.
library;

class MeUser {
  const MeUser({
    required this.id,
    required this.email,
    required this.primaryRole,
    required this.displayName,
    required this.status,
    this.avatarUrl,
  });

  final String id;
  final String email;
  final String primaryRole;
  final String displayName;
  final String status;
  final String? avatarUrl;

  factory MeUser.fromJson(Map<String, dynamic> json) => MeUser(
        id: json['id'] as String,
        email: json['email'] as String,
        primaryRole: json['primaryRole'] as String,
        displayName: (json['displayName'] as String?) ?? '',
        status: (json['status'] as String?) ?? 'ACTIVE',
        avatarUrl: json['avatarUrl'] as String?,
      );
}

class MeStudent {
  const MeStudent({
    required this.id,
    required this.studentNumber,
    required this.fullName,
    required this.enrollmentStatus,
  });

  final String id;
  final String studentNumber;
  final String fullName;
  final String enrollmentStatus;

  // /me uses `id`; the /me/ride student summary uses `studentProfileId`.
  factory MeStudent.fromJson(Map<String, dynamic> json) => MeStudent(
        id: (json['id'] ?? json['studentProfileId']) as String,
        studentNumber: (json['studentNumber'] as String?) ?? '',
        fullName: (json['fullName'] as String?) ?? '',
        enrollmentStatus: (json['enrollmentStatus'] as String?) ?? 'PENDING',
      );
}

class MeResponse {
  const MeResponse({required this.user, this.student});

  final MeUser user;
  final MeStudent? student;

  factory MeResponse.fromJson(Map<String, dynamic> json) => MeResponse(
        user: MeUser.fromJson(json['user'] as Map<String, dynamic>),
        student: json['student'] == null
            ? null
            : MeStudent.fromJson(json['student'] as Map<String, dynamic>),
      );
}

class RideTerm {
  const RideTerm({required this.id, required this.code, required this.name});

  final String id;
  final String code;
  final String name;

  factory RideTerm.fromJson(Map<String, dynamic> json) => RideTerm(
        id: json['id'] as String,
        code: (json['code'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
      );
}

class RouteStop {
  const RouteStop({
    required this.id,
    required this.sequence,
    required this.name,
    this.scheduledInboundTime,
    this.scheduledReturnTime,
  });

  final String id;
  final int sequence;
  final String name;
  final String? scheduledInboundTime;
  final String? scheduledReturnTime;

  factory RouteStop.fromJson(Map<String, dynamic> json) => RouteStop(
        id: json['id'] as String,
        sequence: (json['sequence'] as num?)?.toInt() ?? 0,
        name: (json['name'] as String?) ?? '',
        scheduledInboundTime: json['scheduledInboundTime'] as String?,
        scheduledReturnTime: json['scheduledReturnTime'] as String?,
      );
}

class RideRoute {
  const RideRoute({
    required this.code,
    required this.name,
    required this.stops,
    this.colorHex,
  });

  final String code;
  final String name;
  final String? colorHex;
  final List<RouteStop> stops;

  factory RideRoute.fromJson(Map<String, dynamic> json) => RideRoute(
        code: (json['code'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        colorHex: json['colorHex'] as String?,
        stops: ((json['stops'] as List<dynamic>?) ?? const [])
            .map((s) => RouteStop.fromJson(s as Map<String, dynamic>))
            .toList(),
      );
}

class AssignmentStop {
  const AssignmentStop({
    required this.id,
    required this.name,
    this.sequence,
    this.scheduledInboundTime,
  });

  final String id;
  final String name;
  final int? sequence;
  final String? scheduledInboundTime;

  factory AssignmentStop.fromJson(Map<String, dynamic> json) => AssignmentStop(
        id: json['id'] as String,
        name: (json['name'] as String?) ?? '',
        sequence: (json['sequence'] as num?)?.toInt(),
        scheduledInboundTime: json['scheduledInboundTime'] as String?,
      );
}

class RideAssignment {
  const RideAssignment({
    required this.id,
    required this.routeId,
    required this.status,
    required this.route,
    required this.pickupStop,
    required this.dropStop,
    this.effectiveFrom,
    this.effectiveTo,
  });

  final String id;
  final String routeId;
  final String status;
  final RideRoute route;
  final AssignmentStop pickupStop;
  final AssignmentStop dropStop;
  final String? effectiveFrom;
  final String? effectiveTo;

  factory RideAssignment.fromJson(Map<String, dynamic> json) => RideAssignment(
        id: json['id'] as String,
        routeId: (json['routeId'] as String?) ?? '',
        status: (json['status'] as String?) ?? '',
        route: RideRoute.fromJson(json['route'] as Map<String, dynamic>),
        pickupStop:
            AssignmentStop.fromJson(json['pickupStop'] as Map<String, dynamic>),
        dropStop:
            AssignmentStop.fromJson(json['dropStop'] as Map<String, dynamic>),
        effectiveFrom: json['effectiveFrom'] as String?,
        effectiveTo: json['effectiveTo'] as String?,
      );
}

class TripVehicle {
  const TripVehicle({
    required this.id,
    required this.plateNumber,
    required this.vehicleType,
    this.seatCapacity,
  });

  final String id;
  final String plateNumber;
  final String vehicleType;
  final int? seatCapacity;

  factory TripVehicle.fromJson(Map<String, dynamic> json) => TripVehicle(
        id: json['id'] as String,
        plateNumber: (json['plateNumber'] as String?) ?? '',
        vehicleType: (json['vehicleType'] as String?) ?? '',
        seatCapacity: (json['seatCapacity'] as num?)?.toInt(),
      );
}

class TripDriver {
  const TripDriver({required this.id, required this.fullName});

  final String id;
  final String fullName;

  factory TripDriver.fromJson(Map<String, dynamic> json) => TripDriver(
        id: json['id'] as String,
        fullName: (json['fullName'] as String?) ?? '',
      );
}

class RideTrip {
  const RideTrip({
    required this.tripId,
    required this.serviceDate,
    required this.direction,
    required this.status,
    required this.delayMinutes,
    this.scheduledDepartureAt,
    this.scheduledArrivalAt,
    this.vehicle,
    this.driver,
  });

  final String tripId;
  final String serviceDate;
  final String direction;
  final String status;
  final int delayMinutes;
  final String? scheduledDepartureAt;
  final String? scheduledArrivalAt;
  final TripVehicle? vehicle;
  final TripDriver? driver;

  factory RideTrip.fromJson(Map<String, dynamic> json) => RideTrip(
        tripId: json['tripId'] as String,
        serviceDate: (json['serviceDate'] as String?) ?? '',
        direction: (json['direction'] as String?) ?? '',
        status: (json['status'] as String?) ?? '',
        delayMinutes: (json['delayMinutes'] as num?)?.toInt() ?? 0,
        scheduledDepartureAt: json['scheduledDepartureAt'] as String?,
        scheduledArrivalAt: json['scheduledArrivalAt'] as String?,
        vehicle: json['vehicle'] == null
            ? null
            : TripVehicle.fromJson(json['vehicle'] as Map<String, dynamic>),
        driver: json['driver'] == null
            ? null
            : TripDriver.fromJson(json['driver'] as Map<String, dynamic>),
      );
}

class RideResponse {
  const RideResponse({
    required this.student,
    required this.journeyStatus,
    this.term,
    this.assignment,
    this.inboundTrip,
    this.returnTrip,
  });

  final MeStudent student;
  final RideTerm? term;
  final RideAssignment? assignment;
  final RideTrip? inboundTrip;
  final RideTrip? returnTrip;
  final String? journeyStatus;

  factory RideResponse.fromJson(Map<String, dynamic> json) {
    final trips = (json['trips'] as Map<String, dynamic>?) ?? const {};
    return RideResponse(
      student: MeStudent.fromJson(json['student'] as Map<String, dynamic>),
      term: json['term'] == null
          ? null
          : RideTerm.fromJson(json['term'] as Map<String, dynamic>),
      assignment: json['assignment'] == null
          ? null
          : RideAssignment.fromJson(
              json['assignment'] as Map<String, dynamic>),
      inboundTrip: trips['inbound'] == null
          ? null
          : RideTrip.fromJson(trips['inbound'] as Map<String, dynamic>),
      returnTrip: trips['return'] == null
          ? null
          : RideTrip.fromJson(trips['return'] as Map<String, dynamic>),
      journeyStatus: json['journeyStatus'] as String?,
    );
  }
}

class PageInfo {
  const PageInfo({required this.hasMore, this.nextCursor});

  final String? nextCursor;
  final bool hasMore;

  factory PageInfo.fromJson(Map<String, dynamic> json) => PageInfo(
        nextCursor: json['nextCursor'] as String?,
        hasMore: (json['hasMore'] as bool?) ?? false,
      );
}

class HistoryItem {
  const HistoryItem({
    required this.tripId,
    required this.serviceDate,
    required this.direction,
    required this.routeCode,
    required this.outcome,
    required this.delayMinutes,
    this.plateNumber,
    this.pickupStopName,
    this.boardedAt,
    this.alightedAt,
  });

  final String tripId;
  final String serviceDate;
  final String direction;
  final String routeCode;
  final String outcome;
  final int delayMinutes;
  final String? plateNumber;
  final String? pickupStopName;
  final String? boardedAt;
  final String? alightedAt;

  factory HistoryItem.fromJson(Map<String, dynamic> json) => HistoryItem(
        tripId: json['tripId'] as String,
        serviceDate: (json['serviceDate'] as String?) ?? '',
        direction: (json['direction'] as String?) ?? '',
        routeCode: (json['routeCode'] as String?) ?? '',
        outcome: (json['outcome'] as String?) ?? 'WAITING',
        delayMinutes: (json['delayMinutes'] as num?)?.toInt() ?? 0,
        plateNumber: json['plateNumber'] as String?,
        pickupStopName: json['pickupStopName'] as String?,
        boardedAt: json['boardedAt'] as String?,
        alightedAt: json['alightedAt'] as String?,
      );
}

class HistoryPage {
  const HistoryPage({required this.data, required this.page});

  final List<HistoryItem> data;
  final PageInfo page;

  factory HistoryPage.fromJson(Map<String, dynamic> json) => HistoryPage(
        data: ((json['data'] as List<dynamic>?) ?? const [])
            .map((e) => HistoryItem.fromJson(e as Map<String, dynamic>))
            .toList(),
        page: PageInfo.fromJson(
            (json['page'] as Map<String, dynamic>?) ?? const {}),
      );
}

class NotificationItem {
  const NotificationItem({
    required this.id,
    required this.type,
    required this.severity,
    required this.title,
    required this.body,
    required this.createdAt,
    required this.read,
  });

  final String id;
  final String type;
  final String severity;
  final String title;
  final String body;
  final String createdAt;
  final bool read;

  factory NotificationItem.fromJson(Map<String, dynamic> json) =>
      NotificationItem(
        id: json['id'] as String,
        type: (json['type'] as String?) ?? 'INFO',
        severity: (json['severity'] as String?) ?? 'LOW',
        title: (json['title'] as String?) ?? '',
        body: (json['body'] as String?) ?? '',
        createdAt: (json['createdAt'] as String?) ?? '',
        read: (json['read'] as bool?) ?? false,
      );
}

class NotificationsPage {
  const NotificationsPage({required this.data, required this.page});

  final List<NotificationItem> data;
  final PageInfo page;

  factory NotificationsPage.fromJson(Map<String, dynamic> json) =>
      NotificationsPage(
        data: ((json['data'] as List<dynamic>?) ?? const [])
            .map((e) => NotificationItem.fromJson(e as Map<String, dynamic>))
            .toList(),
        page: PageInfo.fromJson(
            (json['page'] as Map<String, dynamic>?) ?? const {}),
      );
}