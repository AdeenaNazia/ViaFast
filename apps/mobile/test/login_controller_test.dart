import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viafast_mobile/core/api/api_client.dart';
import 'package:viafast_mobile/features/authentication/application/login_controller.dart';
import 'package:viafast_mobile/features/authentication/application/session_controller.dart';
import 'package:viafast_mobile/features/authentication/data/auth_repository.dart';
import 'package:viafast_mobile/features/authentication/data/token_store.dart';

import 'helpers.dart';

void main() {
  group('validators', () {
    test('validateIdentifier', () {
      expect(validateIdentifier(''), isNotNull);
      expect(validateIdentifier('invalid@address'), isNotNull);
      expect(validateIdentifier('a@b.co'), isNull);
      expect(validateIdentifier('ab'), isNotNull); // username too short
      expect(validateIdentifier('abc'), isNull); // username ok
    });

    test('validatePassword', () {
      expect(validatePassword(''), isNotNull);
      expect(validatePassword('123'), isNotNull);
      expect(validatePassword('123456'), isNull);
    });
  });

  ProviderContainer containerWith(FakeAuthRepository auth) {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(auth),
        tokenStoreProvider.overrideWithValue(FakeTokenStore()),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('invalid input sets field errors and never calls the API', () async {
    final auth = FakeAuthRepository(tokens: studentTokens());
    final container = containerWith(auth);

    final ok = await container
        .read(loginControllerProvider.notifier)
        .submit('', '');
    final state = container.read(loginControllerProvider);

    expect(ok, isFalse);
    expect(state.status, LoginStatus.failure);
    expect(state.emailError, isNotNull);
    expect(state.passwordError, isNotNull);
    expect(auth.loginCalls, 0);
  });

  test('valid credentials transition loading -> success and sign in', () async {
    final container = containerWith(FakeAuthRepository(tokens: studentTokens()));

    final future = container
        .read(loginControllerProvider.notifier)
        .submit('a@b.co', 'secret123');

    expect(container.read(loginControllerProvider).status, LoginStatus.loading);

    final ok = await future;
    expect(ok, isTrue);
    expect(container.read(loginControllerProvider).status, LoginStatus.success);
    final session = container.read(sessionControllerProvider);
    expect(session.isAuthenticated, isTrue);
    expect(session.user!.primaryRole, 'STUDENT');
    expect(session.accessToken, 'test-access');
  });

  test('rejected credentials surface a generic failure, no session', () async {
    final container = containerWith(FakeAuthRepository(
      error: const ApiException(
        statusCode: 401,
        code: 'UNAUTHENTICATED',
        message: 'Authentication required.',
      ),
    ));

    final ok = await container
        .read(loginControllerProvider.notifier)
        .submit('a@b.co', 'secret123');

    expect(ok, isFalse);
    final state = container.read(loginControllerProvider);
    expect(state.status, LoginStatus.failure);
    expect(state.errorMessage, isNotNull);
    expect(container.read(sessionControllerProvider).isAuthenticated, isFalse);
  });

  test('non-student roles are refused without establishing a session', () async {
    final container = containerWith(
      FakeAuthRepository(tokens: studentTokens(role: 'PARENT')),
    );

    final ok = await container
        .read(loginControllerProvider.notifier)
        .submit('a@b.co', 'secret123');

    expect(ok, isFalse);
    expect(container.read(loginControllerProvider).errorMessage,
        contains('student accounts only'));
    expect(container.read(sessionControllerProvider).isAuthenticated, isFalse);
  });

  test('network failure shows a reachable-server message', () async {
    final container = containerWith(FakeAuthRepository(error: networkError));

    final ok = await container
        .read(loginControllerProvider.notifier)
        .submit('a@b.co', 'secret123');

    expect(ok, isFalse);
    expect(container.read(loginControllerProvider).errorMessage,
        contains('Cannot reach the ViaFast server'));
  });
}