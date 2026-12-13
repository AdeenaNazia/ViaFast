import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../data/auth_repository.dart';
import 'session_controller.dart';

enum LoginStatus { idle, loading, success, failure }

/// Immutable UI state for the sign-in flow.
class LoginState {
  const LoginState({
    this.status = LoginStatus.idle,
    this.emailError,
    this.passwordError,
    this.errorMessage,
  });

  final LoginStatus status;
  final String? emailError;
  final String? passwordError;
  final String? errorMessage;

  bool get isLoading => status == LoginStatus.loading;
}

final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

/// UI-level convenience only — the backend re-validates authoritatively.
/// The API matches an email (case-insensitive) or an E.164 phone exactly.
String? validateIdentifier(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return 'Email or username is required';
  if (trimmed.contains('@')) {
    if (!_emailPattern.hasMatch(trimmed)) return 'Enter a valid email address';
  } else if (trimmed.length < 3) {
    return 'Username must be at least 3 characters';
  }
  return null;
}

String? validatePassword(String value) {
  if (value.isEmpty) return 'Password is required';
  if (value.length < 6) return 'Password must be at least 6 characters';
  return null;
}

/// Drives the login form against the real `POST /auth/login`. On success the
/// token pair is persisted to secure storage by the session controller and
/// the router guards the student routes. This build serves the Student
/// experience only; other roles are told so instead of being dropped into a
/// dead preview.
class LoginController extends Notifier<LoginState> {
  @override
  LoginState build() => const LoginState();

  Future<bool> submit(String identifier, String password) async {
    final idError = validateIdentifier(identifier);
    final passwordError = validatePassword(password);

    if (idError != null || passwordError != null) {
      state = LoginState(
        status: LoginStatus.failure,
        emailError: idError,
        passwordError: passwordError,
        errorMessage: 'Please fix the highlighted fields.',
      );
      return false;
    }

    state = const LoginState(status: LoginStatus.loading);
    try {
      final tokens = await ref
          .read(authRepositoryProvider)
          .login(identifier.trim(), password);
      if (tokens.user.primaryRole != 'STUDENT') {
        state = const LoginState(
          status: LoginStatus.failure,
          errorMessage:
              'This app currently supports student accounts only. Sign in with a student account.',
        );
        return false;
      }
      await ref.read(sessionControllerProvider.notifier).signIn(tokens);
      state = const LoginState(status: LoginStatus.success);
      return true;
    } on ApiException catch (error) {
      state = LoginState(
        status: LoginStatus.failure,
        errorMessage: error.statusCode == 429
            ? 'Too many sign-in attempts. Please wait a moment and try again.'
            : error.statusCode == 0
                ? error.message
                : 'Sign-in failed. Check your credentials and try again.',
      );
      return false;
    } catch (_) {
      state = const LoginState(
        status: LoginStatus.failure,
        errorMessage: 'Sign-in failed. Please try again.',
      );
      return false;
    }
  }

  void reset() => state = const LoginState();
}

final loginControllerProvider =
    NotifierProvider<LoginController, LoginState>(LoginController.new);