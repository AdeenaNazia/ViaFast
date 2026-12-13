import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viafast_mobile/app/router.dart';
import 'package:viafast_mobile/core/api/api_client.dart';
import 'package:viafast_mobile/core/config/env.dart';
import 'package:viafast_mobile/core/widgets/error_view.dart';
import 'package:viafast_mobile/core/widgets/loading_view.dart';
import 'package:viafast_mobile/features/student/data/student_repository.dart';
import 'package:viafast_mobile/features/student/presentation/student_dashboard_screen.dart';

import 'helpers.dart';

Widget _dashboard(FakeStudentRepository repo) {
  return ProviderScope(
    overrides: [studentRepositoryProvider.overrideWithValue(repo)],
    child: const MaterialApp(home: StudentDashboardScreen()),
  );
}

void main() {
  testWidgets('renders real identity, ride, history and notifications',
      (tester) async {
    await tester.pumpWidget(_dashboard(FakeStudentRepository(
      me: sampleMe(),
      ride: sampleRide(),
      history: sampleHistory(),
      notifications: sampleNotifications(),
    )));
    await tester.pumpAndSettle();

    expect(find.text('Hi, Sarah'), findsOneWidget);
    expect(find.text('Student 22F-3891'), findsOneWidget);
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('R2'), findsOneWidget);
    expect(find.text('Model Town Link'), findsOneWidget);
    expect(find.textContaining('LEB-2417'), findsWidgets);
    expect(find.textContaining('Model Town Stop'), findsWidgets);
    expect(find.text('Waiting for pickup'), findsOneWidget);
    expect(find.text('Fall 2026'), findsOneWidget);

    // Quick actions.
    expect(find.text('My Ride'), findsOneWidget);
    expect(find.text('Ride History'), findsOneWidget);
    expect(find.text('Notifications'), findsWidgets);
    expect(find.text('Profile'), findsOneWidget);

    // Recent sections (below the fold — scroll them into view).
    await tester.scrollUntilVisible(find.text('R2 · To campus'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('R2 · To campus'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Route R2 running late'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Route R2 running late'), findsOneWidget);

    // No simulated tracking anywhere.
    expect(find.textContaining('GPS'), findsOneWidget);
  });

  testWidgets('shows honest empty states with no assignment and no activity',
      (tester) async {
    await tester.pumpWidget(_dashboard(FakeStudentRepository(
      me: sampleMe(),
      ride: sampleRide(withAssignment: false),
      history: sampleHistory(empty: true),
      notifications: sampleNotifications(empty: true),
    )));
    await tester.pumpAndSettle();

    expect(find.text('No active assignment'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('No rides yet'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('No rides yet'), findsOneWidget);
    await tester.scrollUntilVisible(
        find.text('No notifications right now.'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('No notifications right now.'), findsOneWidget);
    expect(find.text('No trip today'), findsNothing);
  });

  testWidgets('shows loading states while requests are in flight',
      (tester) async {
    await tester.pumpWidget(_dashboard(FakeStudentRepository(pending: true)));
    await tester.pump();

    expect(find.byType(LoadingView), findsWidgets);
    expect(find.text('Loading your profile…'), findsOneWidget);
    expect(find.text('Loading your ride…'), findsOneWidget);
  });

  testWidgets('section errors render ErrorView with retry, not a blank screen',
      (tester) async {
    await tester.pumpWidget(_dashboard(FakeStudentRepository(
      me: sampleMe(),
      rideError: networkError,
      historyError: networkError,
      notifications: sampleNotifications(empty: true),
    )));
    await tester.pumpAndSettle();

    // The ride section error is visible immediately; healthy sections render.
    expect(find.byType(ErrorView), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Hi, Sarah'), findsOneWidget);

    // The history section error appears further down, with its own retry.
    await tester.scrollUntilVisible(find.text('Something went wrong'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Try again'), findsWidgets);
    await tester.scrollUntilVisible(
        find.text('No notifications right now.'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('No notifications right now.'), findsOneWidget);
  });

  testWidgets('a 403 on the ride section explains enrollment gating',
      (tester) async {
    await tester.pumpWidget(_dashboard(FakeStudentRepository(
      me: sampleMe(),
      rideError: const ApiException(
        statusCode: 403,
        code: 'FORBIDDEN',
        message: 'You do not have access to this resource.',
      ),
      history: sampleHistory(empty: true),
      notifications: sampleNotifications(empty: true),
    )));
    await tester.pumpAndSettle();

    expect(find.textContaining('enrollment is not active'), findsOneWidget);
  });

  group('student route guard', () {
    test('unauthenticated visitors are sent to sign-in', () {
      for (final route in studentRoutes) {
        expect(guardRedirect(EnvConfig.dev, route), '/login');
        expect(guardRedirect(EnvConfig.prod, route), '/login');
      }
    });

    test('authenticated students pass in every flavor', () {
      for (final route in studentRoutes) {
        expect(
            guardRedirect(EnvConfig.dev, route, isAuthenticated: true), isNull);
        expect(
            guardRedirect(EnvConfig.prod, route, isAuthenticated: true), isNull);
      }
    });

    test('signed-in users skip the login screen', () {
      expect(guardRedirect(EnvConfig.dev, '/login', isAuthenticated: true),
          '/student/home');
      expect(guardRedirect(EnvConfig.dev, '/login'), isNull);
    });

    test('while restoring, every route waits on the splash', () {
      for (final location in ['/', '/login', ...studentRoutes]) {
        expect(guardRedirect(EnvConfig.dev, location, isRestoring: true),
            '/splash');
      }
      expect(guardRedirect(EnvConfig.dev, '/splash', isRestoring: true), isNull);
    });

    test('after restoration the splash resolves by session state', () {
      expect(guardRedirect(EnvConfig.dev, '/splash', isAuthenticated: true),
          '/student/home');
      expect(guardRedirect(EnvConfig.dev, '/splash'), '/');
    });
  });
}