// Opt-in end-to-end check against a real local ViaFast API. Skipped by
// default so the normal `flutter test` run never needs a server:
//
//   flutter test test/e2e/dashboard_live_test.dart \
//     --dart-define=VIAFAST_E2E=true \
//     --dart-define=API_BASE_URL=http://127.0.0.1:8080 \
//     --dart-define=VIAFAST_E2E_IDENTIFIER=dev.student@viafast.test \
//     --dart-define=VIAFAST_E2E_PASSWORD_FILE=C:/path/to/password.txt
//
// The password is read from a file so it never appears on a command line.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:viafast_mobile/core/api/api_client.dart';
import 'package:viafast_mobile/core/config/env.dart';
import 'package:viafast_mobile/core/widgets/app_button.dart';
import 'package:viafast_mobile/core/widgets/error_view.dart';
import 'package:viafast_mobile/features/authentication/application/session_controller.dart';
import 'package:viafast_mobile/features/authentication/data/auth_repository.dart';
import 'package:viafast_mobile/features/authentication/data/token_store.dart';

import '../helpers.dart';
import 'package:viafast_mobile/features/student/application/student_providers.dart';

const bool _enabled = bool.fromEnvironment('VIAFAST_E2E');
const String _identifier = String.fromEnvironment('VIAFAST_E2E_IDENTIFIER',
    defaultValue: 'dev.student@viafast.test');
const String _passwordFile = String.fromEnvironment('VIAFAST_E2E_PASSWORD_FILE');

/// Opens a fresh connection per request. The widget test runs on a simulated
/// clock, so the HTTP client's idle keep-alive timers never fire and a request
/// can wait forever on a pooled connection the server has closed.
class _FreshConnectionClient extends http.BaseClient {
  final http.Client _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['connection'] = 'close';
    return _inner.send(request);
  }
}

final String? _skip = !_enabled || _passwordFile.isEmpty
    ? 'Set --dart-define=VIAFAST_E2E=true (and VIAFAST_E2E_PASSWORD_FILE) to run'
    : null;

/// Lets real network I/O finish between frames: wait on the real clock, then
/// pump. Loops until [until] is on screen or the budget runs out.
Future<void> _settle(WidgetTester tester,
    {Finder? until, int attempts = 80}) async {
  for (var i = 0; i < attempts; i++) {
    if (until != null && until.evaluate().isNotEmpty) break;
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    // Real I/O completes in steps; each pump flushes another round of work.
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump();
    }
  }
  await tester.pump();
}

void main() {
  late String password;
  late AuthTokens sharedTokens;

  ProviderContainer containerWith(FakeTokenStore store) {
    final container = ProviderContainer(overrides: [
      envConfigProvider.overrideWithValue(EnvConfig.dev),
      tokenStoreProvider.overrideWithValue(store),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  Future<AuthTokens> loginAs(ProviderContainer container) =>
      container.read(authRepositoryProvider).login(_identifier, password);

  setUpAll(() async {
    if (_skip != null) return;
    // flutter_test replaces HttpClient with a client that fails every
    // request; this is the one suite that must reach a real server.
    HttpOverrides.global = null;
    password = await File(_passwordFile).readAsString();
    // One login is shared by the non-UI tests: the API rate-limits /auth/login,
    // so signing in per test trips a 429 after a couple of runs.
    final boot = containerWith(FakeTokenStore());
    sharedTokens = await loginAs(boot);
    boot.dispose();
  });

  /// Sends an expired-style access token once; after that it behaves like the
  /// real client and reads the current token from the session.
  ApiClient staleClient(ProviderContainer container) {
    var calls = 0;
    return ApiClient(
      baseUrl: EnvConfig.dev.apiBaseUrl!,
      httpClient: http.Client(),
      accessToken: () => calls++ == 0
          ? 'not-a-valid-access-token'
          : container.read(sessionControllerProvider).accessToken,
      tryRefresh: () =>
          container.read(sessionControllerProvider.notifier).tryRefresh(),
    );
  }

  test('ApiClient refreshes once on a 401 against the live API',
      skip: _skip, () async {
    final store = FakeTokenStore();
    final container = containerWith(store);
    final session = container.read(sessionControllerProvider.notifier);
    final tokens = sharedTokens;
    await session.signIn(tokens);

    final me = await staleClient(container).getJson('/me');

    expect(me['student']['studentNumber'], 'DEV-STU-0001');
    expect(container.read(sessionControllerProvider).isAuthenticated, isTrue);
    // The pair was rotated and the rotated refresh token persisted.
    expect(store.stored!.refreshToken, isNot(tokens.refreshToken));
  });

  test('a rejected refresh wipes the session and surfaces 401',
      skip: _skip, () async {
    final store = FakeTokenStore();
    final container = containerWith(store);
    final session = container.read(sessionControllerProvider.notifier);
    final tokens = sharedTokens;
    await session.signIn(AuthTokens(
      accessToken: tokens.accessToken,
      refreshToken: 'not-a-valid-refresh-token',
      expiresIn: tokens.expiresIn,
      user: tokens.user,
    ));

    await expectLater(
      staleClient(container).getJson('/me'),
      throwsA(isA<ApiException>().having((e) => e.isUnauthenticated, 'isUnauthenticated', isTrue)),
    );
    expect(container.read(sessionControllerProvider).isAuthenticated, isFalse);
    expect(store.stored, isNull);
  });

  testWidgets('sign in, dashboard, sub-screens, refresh and sign out',
      skip: _skip != null, (tester) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildTestApp(overrides: [
      apiClientProvider.overrideWith((ref) => ApiClient(
        baseUrl: EnvConfig.dev.apiBaseUrl!,
        httpClient: _FreshConnectionClient(),
        accessToken: () => ref.read(sessionControllerProvider).accessToken,
        tryRefresh: () =>
            ref.read(sessionControllerProvider.notifier).tryRefresh(),
      )),
    ]));
    await _settle(tester, until: find.widgetWithText(AppButton, 'Sign in'));

    await tester.tap(find.widgetWithText(AppButton, 'Sign in'));
    await _settle(tester, until: find.text('Welcome back'));

    await tester.enterText(find.byType(TextField).at(0), _identifier);
    await tester.enterText(find.byType(TextField).at(1), password);
    await tester.tap(find.widgetWithText(AppButton, 'Continue'));

    // The ride card renders last in practice; wait for it, not the fastest
    // section, before asserting on the whole dashboard.
    await _settle(tester, until: find.textContaining('DEV-SYNTH-0001'));
    await _settle(tester,
        until: find.text('Dev fixture: your synthetic ride is ready'));

    // Profile and today's ride, straight from /me and /me/ride.
    expect(find.text('Hi, Dev'), findsOneWidget);
    expect(find.text('Student DEV-STU-0001'), findsOneWidget);
    expect(find.text('DEV-R1'), findsWidgets);
    expect(find.text('Dev Corridor (SYNTHETIC)'), findsOneWidget);
    expect(find.text('On board'), findsOneWidget);
    expect(find.textContaining('DEV-SYNTH-0001 · Coaster'), findsOneWidget);
    expect(find.textContaining('Dev Stop B (SYNTHETIC) · 7:20 AM'), findsOneWidget);
    expect(find.textContaining('Dev Stop B (SYNTHETIC)'), findsWidgets);
    expect(find.text('Campus Main Gate (DEV)'), findsWidgets);

    // No section is left in an error or loading state.
    expect(find.byType(ErrorView), findsNothing);
    expect(find.text('Something went wrong. Please try again.'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // Sub-screens join values with labels and times ("Driver: …", "Stop · 7:20
    // AM"), so match on the value rather than the whole rendered string.
    Future<void> openAndBack(String action, List<String> expects) async {
      // The quick-action tile: section headers can share the same label.
      await tester.tap(find.descendant(
          of: find.byType(GridView), matching: find.text(action)));
      await tester.pump(const Duration(milliseconds: 600));
      await _settle(tester, until: find.textContaining(expects.first));
      for (final text in expects) {
        expect(find.textContaining(text), findsWidgets,
            reason: '$action should show "$text"');
      }
      await tester.tap(find.byType(BackButton));
      // Let the pop transition finish before the next tap, which would
      // otherwise land on the departing screen.
      await tester.pump(const Duration(milliseconds: 500));
      await _settle(tester, until: find.text('Hi, Dev'));
    }

    await openAndBack('My Ride', ['Dev Driver (SYNTHETIC)']);
    await openAndBack('Ride History', ['In progress']);
    await openAndBack('Notifications',
        ['Dev fixture: your synthetic ride is ready']);
    await openAndBack('Profile', ['dev.student@viafast.test']);

    // The refresh action re-fetches every section and keeps rendering data.
    final container = ProviderScope.containerOf(tester.element(find.text('Hi, Dev')));
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    // Wait until every section has finished re-fetching.
    bool allSectionsLoaded() => [
          studentMeProvider,
          studentRideProvider,
          recentHistoryProvider,
          recentNotificationsProvider,
        ].every((p) {
          final value = container.read(p);
          return value.hasValue && !value.isLoading;
        });
    for (var i = 0; i < 300 && !allSectionsLoaded(); i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(allSectionsLoaded(), isTrue, reason: 'refresh should finish');
    expect(find.text('Hi, Dev'), findsOneWidget);
    expect(find.textContaining('DEV-SYNTH-0001 · Coaster'), findsOneWidget);
    expect(find.byType(ErrorView), findsNothing);

    final refreshTokenBeforeSignOut =
        container.read(sessionControllerProvider).refreshToken!;
    expect(refreshTokenBeforeSignOut, isNotEmpty);

    await tester.tap(find.byTooltip('Sign out'));
    await _settle(tester, until: find.text('Welcome back'));

    expect(find.text('Hi, Dev'), findsNothing);
    final signedOutSession = container.read(sessionControllerProvider);
    expect(signedOutSession.isAuthenticated, isFalse);

    // Signing out must also revoke the refresh token on the server. The API
    // allows only a few auth requests per 5 minutes, so a 429 here means the
    // limiter was reached and the check is inconclusive — not that the token
    // is still valid.
    final revoked = await tester.runAsync(() async {
      try {
        await container
            .read(authRepositoryProvider)
            .refresh(refreshTokenBeforeSignOut);
        return false;
      } on ApiException catch (error) {
        if (error.statusCode == 429) return null;
        return error.isUnauthenticated;
      }
    });
    expect(revoked, isNot(false), reason: 'refresh token should be revoked');
    if (revoked == null) {
      markTestSkipped('auth rate limit reached; revocation not verifiable');
    }
  });
}
