import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viafast_mobile/core/api/api_client.dart';
import 'package:viafast_mobile/features/authentication/application/session_controller.dart';
import 'package:viafast_mobile/features/authentication/data/auth_repository.dart';
import 'package:viafast_mobile/features/authentication/data/token_store.dart';

import 'helpers.dart';

const ApiException _revoked = ApiException(
  statusCode: 401,
  code: 'UNAUTHENTICATED',
  message: 'Refresh token revoked.',
);

void main() {
  ProviderContainer containerWith({
    FakeAuthRepository? auth,
    FakeTokenStore? store,
  }) {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider
            .overrideWithValue(auth ?? FakeAuthRepository(tokens: studentTokens())),
        tokenStoreProvider.overrideWithValue(store ?? FakeTokenStore()),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  StoredSession storedSession() => StoredSession(
        accessToken: 'old-access',
        refreshToken: 'old-refresh',
        user: studentTokens().user,
      );

  test('sign-in persists the token pair and user to secure storage', () async {
    final store = FakeTokenStore();
    final container = containerWith(store: store);

    await container
        .read(sessionControllerProvider.notifier)
        .signIn(studentTokens());

    expect(store.writes, 1);
    expect(store.stored!.accessToken, 'test-access');
    expect(store.stored!.refreshToken, 'test-refresh');
    expect(store.stored!.user.id, 'u1');
  });

  test('startup restores a stored session and rotates the token pair',
      () async {
    final store = FakeTokenStore(stored: storedSession());
    final container = containerWith(store: store);

    expect(container.read(sessionControllerProvider).isRestoring, isTrue);
    await container.read(sessionControllerProvider.notifier).restored;

    final session = container.read(sessionControllerProvider);
    expect(session.isRestoring, isFalse);
    expect(session.isAuthenticated, isTrue);
    expect(session.accessToken, 'test-access');
    expect(store.stored!.refreshToken, 'test-refresh');
  });

  test('a revoked stored session is wiped from memory and storage', () async {
    final store = FakeTokenStore(stored: storedSession());
    final container = containerWith(
      auth: FakeAuthRepository(error: _revoked),
      store: store,
    );

    await container.read(sessionControllerProvider.notifier).restored;

    expect(container.read(sessionControllerProvider).isAuthenticated, isFalse);
    expect(container.read(sessionControllerProvider).isRestoring, isFalse);
    expect(store.stored, isNull);
  });

  test('offline startup keeps the stored session for a later retry', () async {
    final store = FakeTokenStore(stored: storedSession());
    final container = containerWith(
      auth: FakeAuthRepository(error: networkError),
      store: store,
    );

    await container.read(sessionControllerProvider.notifier).restored;

    final session = container.read(sessionControllerProvider);
    expect(session.isAuthenticated, isTrue);
    expect(session.accessToken, 'old-access');
    expect(store.stored, isNotNull);
  });

  test('no stored session settles unauthenticated', () async {
    final container = containerWith();

    await container.read(sessionControllerProvider.notifier).restored;

    final session = container.read(sessionControllerProvider);
    expect(session.isRestoring, isFalse);
    expect(session.isAuthenticated, isFalse);
  });

  test('sign-out revokes server-side and wipes secure storage', () async {
    final auth = FakeAuthRepository(tokens: studentTokens());
    final store = FakeTokenStore();
    final container = containerWith(auth: auth, store: store);
    final notifier = container.read(sessionControllerProvider.notifier);

    await notifier.signIn(studentTokens());
    await notifier.signOut();

    expect(auth.logoutCalls, 1);
    expect(store.stored, isNull);
    expect(container.read(sessionControllerProvider).isAuthenticated, isFalse);
  });

  test('a rejected refresh clears the session and secure storage', () async {
    final store = FakeTokenStore();
    final container = containerWith(
      auth: FakeAuthRepository(error: _revoked),
      store: store,
    );
    final notifier = container.read(sessionControllerProvider.notifier);

    await notifier.signIn(studentTokens());
    final ok = await notifier.tryRefresh();

    expect(ok, isFalse);
    expect(store.stored, isNull);
    expect(container.read(sessionControllerProvider).isAuthenticated, isFalse);
  });

  test('a network-failed refresh keeps the session for a later retry',
      () async {
    final store = FakeTokenStore();
    final container = containerWith(
      auth: FakeAuthRepository(error: networkError),
      store: store,
    );
    final notifier = container.read(sessionControllerProvider.notifier);

    await notifier.signIn(studentTokens());
    final ok = await notifier.tryRefresh();

    expect(ok, isFalse);
    expect(store.stored, isNotNull);
    expect(container.read(sessionControllerProvider).isAuthenticated, isTrue);
  });
}