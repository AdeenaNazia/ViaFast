import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:viafast_mobile/core/api/api_client.dart';
import 'package:viafast_mobile/core/widgets/app_button.dart';
import 'package:viafast_mobile/features/authentication/data/auth_repository.dart';
import 'package:viafast_mobile/features/authentication/data/token_store.dart';
import 'package:viafast_mobile/features/student/data/student_repository.dart';

import 'helpers.dart';

Future<void> _gotoLogin(WidgetTester tester,
    {List<Override> overrides = const []}) async {
  await tester.pumpWidget(buildTestApp(overrides: overrides));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(AppButton, 'Sign in'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('empty submit shows validation errors', (tester) async {
    await _gotoLogin(tester);

    await tester.tap(find.widgetWithText(AppButton, 'Continue'));
    await tester.pump();

    expect(find.text('Email or username is required'), findsOneWidget);
    expect(find.text('Password is required'), findsOneWidget);
    expect(find.text('Please fix the highlighted fields.'), findsOneWidget);
  });

  testWidgets('malformed email shows a format error', (tester) async {
    await _gotoLogin(tester);

    await tester.enterText(find.byType(TextField).at(0), 'invalid@address');
    await tester.enterText(find.byType(TextField).at(1), 'secret123');
    await tester.tap(find.widgetWithText(AppButton, 'Continue'));
    await tester.pump();

    expect(find.text('Enter a valid email address'), findsOneWidget);
  });

  testWidgets('valid submit shows loading then reaches the student dashboard',
      (tester) async {
    await _gotoLogin(tester, overrides: [
      authRepositoryProvider
          .overrideWithValue(FakeAuthRepository(tokens: studentTokens())),
      studentRepositoryProvider.overrideWithValue(FakeStudentRepository(
        me: sampleMe(),
        ride: sampleRide(withAssignment: false),
        history: sampleHistory(empty: true),
        notifications: sampleNotifications(empty: true),
      )),
    ]);

    await tester.enterText(find.byType(TextField).at(0), 'student@viafast.dev');
    await tester.enterText(find.byType(TextField).at(1), 'secret123');
    await tester.tap(find.widgetWithText(AppButton, 'Continue'));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsWidgets);

    await tester.pumpAndSettle();

    expect(find.text('Hi, Sarah'), findsOneWidget);
    expect(find.text('No active assignment'), findsOneWidget);
  });

  testWidgets('rejected credentials stay on the login screen with an error',
      (tester) async {
    await _gotoLogin(tester, overrides: [
      authRepositoryProvider.overrideWithValue(FakeAuthRepository(
        error: const ApiException(
          statusCode: 401,
          code: 'UNAUTHENTICATED',
          message: 'Authentication required.',
        ),
      )),
    ]);

    await tester.enterText(find.byType(TextField).at(0), 'student@viafast.dev');
    await tester.enterText(find.byType(TextField).at(1), 'secret123');
    await tester.tap(find.widgetWithText(AppButton, 'Continue'));
    await tester.pumpAndSettle();

    expect(find.text('Sign-in failed. Check your credentials and try again.'),
        findsOneWidget);
    expect(find.text('Welcome back'), findsOneWidget);
  });

  testWidgets('sub-screens always offer a way back to the dashboard',
      (tester) async {
    await _gotoLogin(tester, overrides: [
      authRepositoryProvider
          .overrideWithValue(FakeAuthRepository(tokens: studentTokens())),
      studentRepositoryProvider.overrideWithValue(FakeStudentRepository(
        me: sampleMe(),
        ride: sampleRide(withAssignment: false),
        history: sampleHistory(empty: true),
        notifications: sampleNotifications(empty: true),
      )),
    ]);

    await tester.enterText(find.byType(TextField).at(0), 'student@viafast.dev');
    await tester.enterText(find.byType(TextField).at(1), 'secret123');
    await tester.tap(find.widgetWithText(AppButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Hi, Sarah'), findsOneWidget);

    // Opened from the dashboard: the back button returns to it.
    await tester.tap(find.text('My Ride'));
    await tester.pumpAndSettle();
    expect(find.text('My Ride'), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Hi, Sarah'), findsOneWidget);

    // Opened directly (deep link): no stack to pop, so the back button goes
    // to the dashboard instead of leaving the student stranded.
    final context = tester.element(find.text('Hi, Sarah'));
    GoRouter.of(context).go('/student/history');
    await tester.pumpAndSettle();
    expect(find.text('Ride History'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Hi, Sarah'), findsOneWidget);
  });

  testWidgets('a stored session restores straight to the student dashboard',
      (tester) async {
    await tester.pumpWidget(buildTestApp(
      tokenStore: FakeTokenStore(
        stored: StoredSession(
          accessToken: 'old-access',
          refreshToken: 'old-refresh',
          user: studentTokens().user,
        ),
      ),
      overrides: [
        authRepositoryProvider
            .overrideWithValue(FakeAuthRepository(tokens: studentTokens())),
        studentRepositoryProvider.overrideWithValue(FakeStudentRepository(
          me: sampleMe(),
          ride: sampleRide(withAssignment: false),
          history: sampleHistory(empty: true),
          notifications: sampleNotifications(empty: true),
        )),
      ],
    ));
    await tester.pumpAndSettle();

    expect(find.text('Hi, Sarah'), findsOneWidget);
    expect(find.text('Welcome back'), findsNothing);
  });
}