import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:viafast_mobile/app/app.dart';
import 'package:viafast_mobile/core/api/api_client.dart';
import 'package:viafast_mobile/core/config/env.dart';
import 'package:viafast_mobile/features/authentication/data/auth_repository.dart';
import 'package:viafast_mobile/features/authentication/data/token_store.dart';
import 'package:viafast_mobile/features/student/data/student_models.dart';
import 'package:viafast_mobile/features/student/data/student_repository.dart';

/// Wraps the app in a [ProviderScope] with a controllable environment so tests
/// can exercise both dev and prod behavior. Secure storage always defaults to
/// an in-memory fake so widget tests never touch platform channels.
Widget buildTestApp({
  EnvConfig env = EnvConfig.dev,
  TokenStore? tokenStore,
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    overrides: [
      envConfigProvider.overrideWithValue(env),
      tokenStoreProvider.overrideWithValue(tokenStore ?? FakeTokenStore()),
      ...overrides,
    ],
    child: const ViaFastApp(),
  );
}

/// In-memory stand-in for the platform secure store.
class FakeTokenStore implements TokenStore {
  FakeTokenStore({this.stored});

  StoredSession? stored;
  int writes = 0;
  int clears = 0;

  @override
  Future<StoredSession?> read() async => stored;

  @override
  Future<void> write(AuthTokens tokens) async {
    writes++;
    stored = StoredSession(
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      user: tokens.user,
    );
  }

  @override
  Future<void> clear() async {
    clears++;
    stored = null;
  }
}

/// Scripted auth backend for tests — never touches the network.
class FakeAuthRepository implements AuthRepository {
  FakeAuthRepository({this.tokens, this.error});

  final AuthTokens? tokens;
  final Object? error;
  int loginCalls = 0;
  int logoutCalls = 0;

  @override
  Future<AuthTokens> login(String identifier, String password) async {
    loginCalls++;
    if (error != null) throw error!;
    return tokens!;
  }

  @override
  Future<AuthTokens> refresh(String refreshToken) async {
    if (error != null) throw error!;
    return tokens!;
  }

  @override
  Future<void> logout(String? refreshToken) async {
    logoutCalls++;
  }
}

AuthTokens studentTokens({String role = 'STUDENT'}) => AuthTokens(
      accessToken: 'test-access',
      refreshToken: 'test-refresh',
      expiresIn: 900,
      user: AuthUser(
        id: 'u1',
        email: 'student@viafast.dev',
        primaryRole: role,
        displayName: 'Test Student',
      ),
    );

/// Scripted Student API for tests — never touches the network.
class FakeStudentRepository implements StudentRepository {
  FakeStudentRepository({
    this.me,
    this.ride,
    this.history,
    this.notifications,
    this.error,
    this.meError,
    this.rideError,
    this.historyError,
    this.notificationsError,
    this.pending = false,
  });

  final MeResponse? me;
  final RideResponse? ride;
  final HistoryPage? history;
  final NotificationsPage? notifications;
  final Object? error;
  final Object? meError;
  final Object? rideError;
  final Object? historyError;
  final Object? notificationsError;

  /// When true, futures never complete so loading states can be asserted.
  final bool pending;

  Future<T> _resolve<T>(T? value, Object? sectionError) {
    if (pending) return Completer<T>().future;
    final failure = sectionError ?? error;
    if (failure != null) return Future<T>.error(failure);
    return Future<T>.value(value);
  }

  @override
  Future<MeResponse> fetchMe() => _resolve(me, meError);

  @override
  Future<RideResponse> fetchRide() => _resolve(ride, rideError);

  @override
  Future<HistoryPage> fetchHistory({int limit = 20, String? cursor}) =>
      _resolve(history, historyError);

  @override
  Future<NotificationsPage> fetchNotifications({
    int limit = 20,
    String? cursor,
  }) =>
      _resolve(notifications, notificationsError);
}

const ApiException networkError = ApiException(
  statusCode: 0,
  code: 'NETWORK',
  message: 'Cannot reach the ViaFast server. Check your connection and try again.',
);

MeResponse sampleMe() => const MeResponse(
      user: MeUser(
        id: 'u1',
        email: 'sarah@campus.edu',
        primaryRole: 'STUDENT',
        displayName: 'Sarah Ahmed',
        status: 'ACTIVE',
      ),
      student: MeStudent(
        id: 'sp1',
        studentNumber: '22F-3891',
        fullName: 'Sarah Ahmed',
        enrollmentStatus: 'ACTIVE',
      ),
    );

RideResponse sampleRide({bool withAssignment = true}) => RideResponse(
      student: sampleMe().student!,
      journeyStatus: withAssignment ? 'WAITING' : null,
      term: withAssignment
          ? const RideTerm(id: 't1', code: 'FA26', name: 'Fall 2026')
          : null,
      assignment: withAssignment
          ? const RideAssignment(
              id: 'a1',
              routeId: 'r1',
              status: 'ACTIVE',
              effectiveFrom: '2026-08-01',
              route: RideRoute(
                code: 'R2',
                name: 'Model Town Link',
                colorHex: '#3b82f6',
                stops: [
                  RouteStop(
                      id: 's1',
                      sequence: 1,
                      name: 'Campus Gate',
                      scheduledInboundTime: '07:15'),
                  RouteStop(
                      id: 's2',
                      sequence: 2,
                      name: 'Model Town Stop',
                      scheduledInboundTime: '07:25'),
                ],
              ),
              pickupStop: AssignmentStop(
                  id: 's2',
                  name: 'Model Town Stop',
                  sequence: 2,
                  scheduledInboundTime: '07:25'),
              dropStop: AssignmentStop(id: 's1', name: 'Campus Gate', sequence: 1),
            )
          : null,
      inboundTrip: withAssignment
          ? const RideTrip(
              tripId: 'trip1',
              serviceDate: '2026-10-11',
              direction: 'INBOUND',
              status: 'SCHEDULED',
              delayMinutes: 0,
              vehicle: TripVehicle(
                  id: 'v1',
                  plateNumber: 'LEB-2417',
                  vehicleType: 'COASTER',
                  seatCapacity: 30),
            )
          : null,
    );

HistoryPage sampleHistory({bool empty = false}) => HistoryPage(
      data: empty
          ? const []
          : const [
              HistoryItem(
                tripId: 'trip0',
                serviceDate: '2026-10-10',
                direction: 'INBOUND',
                routeCode: 'R2',
                outcome: 'COMPLETED',
                delayMinutes: 0,
                plateNumber: 'LEB-2417',
                pickupStopName: 'Model Town Stop',
              ),
            ],
      page: const PageInfo(hasMore: false),
    );

NotificationsPage sampleNotifications({bool empty = false}) => NotificationsPage(
      data: empty
          ? const []
          : const [
              NotificationItem(
                id: 'n1',
                type: 'DELAY',
                severity: 'MEDIUM',
                title: 'Route R2 running late',
                body: 'Expect a 10 minute delay this morning.',
                createdAt: '2026-10-11T02:00:00.000Z',
                read: false,
              ),
            ],
      page: const PageInfo(hasMore: false),
    );