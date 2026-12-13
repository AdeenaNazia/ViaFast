import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:viafast_mobile/features/student/data/student_models.dart';

/// Parses the exact api-contract §3–4 example payloads.
void main() {
  test('MeResponse parses the contract example', () {
    final me = MeResponse.fromJson(jsonDecode('''
{
  "user": { "id": "01J", "email": "s@campus.edu", "primaryRole": "STUDENT", "displayName": "Sarah Ahmed", "avatarUrl": null, "status": "ACTIVE" },
  "student": { "id": "01JS", "studentNumber": "22F-3891", "fullName": "Sarah Ahmed", "enrollmentStatus": "ACTIVE" },
  "activeAssignment": { "id": "01JA", "routeId": "01JR", "pickupStopId": "01JP", "dropStopId": "01JD" }
}
''') as Map<String, dynamic>);
    expect(me.user.displayName, 'Sarah Ahmed');
    expect(me.user.status, 'ACTIVE');
    expect(me.student!.studentNumber, '22F-3891');
    expect(me.student!.enrollmentStatus, 'ACTIVE');
  });

  test('MeResponse tolerates a missing student profile', () {
    final me = MeResponse.fromJson(jsonDecode('''
{ "user": { "id": "01J", "email": "a@campus.edu", "primaryRole": "ADMIN", "displayName": "Admin", "avatarUrl": null, "status": "ACTIVE" } }
''') as Map<String, dynamic>);
    expect(me.student, isNull);
  });

  test('RideResponse parses the full contract example', () {
    final ride = RideResponse.fromJson(jsonDecode('''
{
  "student": { "studentProfileId": "01J", "studentNumber": "22F-3891", "fullName": "Sarah Ahmed", "enrollmentStatus": "ACTIVE" },
  "term": { "id": "01JT", "code": "FA26", "name": "Fall 2026", "startDate": "2026-08-01", "endDate": "2026-12-31" },
  "assignment": {
    "id": "01JA", "routeId": "01JR", "status": "ACTIVE",
    "effectiveFrom": "2026-08-01", "effectiveTo": null,
    "route": {
      "code": "R2", "name": "Model Town Link", "colorHex": "#3b82f6",
      "stops": [
        { "id": "01JS1", "sequence": 1, "name": "Campus Gate", "latitude": 30.2, "longitude": 71.4, "scheduledInboundTime": "07:15", "scheduledReturnTime": "15:40" }
      ]
    },
    "pickupStop": { "id": "01JS2", "name": "Model Town Stop", "sequence": 2, "scheduledInboundTime": "07:25" },
    "dropStop": { "id": "01JS8", "name": "Campus Gate", "sequence": 8 }
  },
  "trips": {
    "inbound": {
      "tripId": "01JTR", "serviceDate": "2026-10-11", "direction": "INBOUND",
      "status": "IN_PROGRESS",
      "scheduledDepartureAt": "2026-10-11T02:15:00.000Z",
      "scheduledArrivalAt": "2026-10-11T02:50:00.000Z",
      "delayMinutes": 1,
      "vehicle": { "id": "01JV", "plateNumber": "LEB-2417", "vehicleType": "COASTER", "seatCapacity": 30 },
      "driver": { "id": "01JD", "fullName": "Driver One", "ratingAvg": null },
      "tracking": null
    },
    "return": null
  },
  "journeyStatus": "WAITING"
}
''') as Map<String, dynamic>);
    expect(ride.term!.code, 'FA26');
    expect(ride.assignment!.route.code, 'R2');
    expect(ride.assignment!.route.stops.single.scheduledInboundTime, '07:15');
    expect(ride.assignment!.pickupStop.name, 'Model Town Stop');
    expect(ride.inboundTrip!.vehicle!.plateNumber, 'LEB-2417');
    expect(ride.inboundTrip!.delayMinutes, 1);
    expect(ride.returnTrip, isNull);
    expect(ride.journeyStatus, 'WAITING');
  });

  test('RideResponse parses the valid no-assignment 200 shape', () {
    final ride = RideResponse.fromJson(jsonDecode('''
{
  "student": { "studentProfileId": "01J", "studentNumber": "22F-3891", "fullName": "Sarah Ahmed", "enrollmentStatus": "ACTIVE" },
  "term": null, "assignment": null,
  "trips": { "inbound": null, "return": null },
  "journeyStatus": null
}
''') as Map<String, dynamic>);
    expect(ride.assignment, isNull);
    expect(ride.term, isNull);
    expect(ride.inboundTrip, isNull);
    expect(ride.returnTrip, isNull);
    expect(ride.journeyStatus, isNull);
  });

  test('RideTrip tolerates null vehicle and driver', () {
    final ride = RideResponse.fromJson(jsonDecode('''
{
  "student": { "studentProfileId": "01J", "studentNumber": "X", "fullName": "X", "enrollmentStatus": "ACTIVE" },
  "term": null,
  "assignment": null,
  "trips": { "inbound": { "tripId": "t", "serviceDate": "2026-10-11", "direction": "INBOUND", "status": "SCHEDULED", "delayMinutes": 0, "vehicle": null, "driver": null, "tracking": null }, "return": null },
  "journeyStatus": null
}
''') as Map<String, dynamic>);
    expect(ride.inboundTrip!.vehicle, isNull);
    expect(ride.inboundTrip!.driver, isNull);
  });

  test('HistoryPage parses items and the cursor envelope', () {
    final page = HistoryPage.fromJson(jsonDecode('''
{
  "data": [
    { "tripId": "01J", "serviceDate": "2026-10-11", "direction": "INBOUND", "routeCode": "R2",
      "plateNumber": null, "pickupStopName": "Model Town Stop", "boardedAt": null,
      "alightedAt": null, "outcome": "WAITING", "delayMinutes": 0 }
  ],
  "page": { "nextCursor": "abc", "hasMore": true }
}
''') as Map<String, dynamic>);
    expect(page.data.single.outcome, 'WAITING');
    expect(page.data.single.plateNumber, isNull);
    expect(page.page.nextCursor, 'abc');
    expect(page.page.hasMore, isTrue);
  });

  test('NotificationsPage parses items including read state', () {
    final page = NotificationsPage.fromJson(jsonDecode('''
{
  "data": [
    { "id": "01J", "type": "DELAY", "severity": "MEDIUM", "title": "Late", "body": "10 min",
      "createdAt": "2026-10-11T02:00:00.000Z", "read": true,
      "refs": { "tripId": null, "routeId": "01JR", "vehicleId": null, "studentId": null } }
  ],
  "page": { "nextCursor": null, "hasMore": false }
}
''') as Map<String, dynamic>);
    expect(page.data.single.read, isTrue);
    expect(page.data.single.severity, 'MEDIUM');
    expect(page.page.hasMore, isFalse);
  });
}