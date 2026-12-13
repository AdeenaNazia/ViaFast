import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../data/auth_repository.dart';
import '../data/token_store.dart';

/// The router watches this state to guard the student routes. While
/// [isRestoring] is true the app shows a splash instead of guessing between
/// welcome and dashboard.
class SessionState {
  const SessionState({
    this.user,
    this.accessToken,
    this.refreshToken,
    this.isRestoring = false,
  });

  final AuthUser? user;
  final String? accessToken;
  final String? refreshToken;
  final bool isRestoring;

  bool get isAuthenticated => accessToken != null && user != null;
}

/// Owns the session lifecycle: secure persistence, startup restoration,
/// rotation after a 401, and sign-out. Tokens live in the platform secure
/// store ([TokenStore]) and in memory only while the app runs.
class SessionController extends Notifier<SessionState> {
  Future<void>? _restoration;

  @override
  SessionState build() {
    _restoration = _restore();
    return const SessionState(isRestoring: true);
  }

  /// Completes when startup restoration has settled (success or failure).
  Future<void> get restored => _restoration ?? Future<void>.value();

  Future<void> _restore() async {
    final store = ref.read(tokenStoreProvider);
    StoredSession? stored;
    try {
      stored = await store.read();
    } catch (_) {
      stored = null;
    }
    // A sign-in or sign-out while restoration was in flight wins; never
    // overwrite a session that is already settled.
    if (!state.isRestoring) return;
    if (stored == null) {
      state = const SessionState();
      return;
    }
    try {
      // Validate the stored refresh token and rotate immediately so the
      // restored session never starts on a stale access token.
      final tokens =
          await ref.read(authRepositoryProvider).refresh(stored.refreshToken);
      if (!state.isRestoring) return;
      await signIn(tokens);
    } on ApiException catch (error) {
      if (!state.isRestoring) return;
      if (error.statusCode == 0) {
        // Offline: keep the stored session. The access token may still be
        // valid, and the 401 retry will refresh once the server is reachable.
        state = SessionState(
          user: stored.user,
          accessToken: stored.accessToken,
          refreshToken: stored.refreshToken,
        );
      } else {
        await _clearSession();
      }
    } catch (_) {
      if (!state.isRestoring) return;
      await _clearSession();
    }
  }

  Future<void> signIn(AuthTokens tokens) async {
    state = SessionState(
      user: tokens.user,
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
    );
    try {
      await ref.read(tokenStoreProvider).write(tokens);
    } catch (_) {
      // A storage failure must not block sign-in; the session still works
      // in memory, the user just signs in again after a restart.
    }
  }

  /// Rotates the token pair after a 401. Returns false when refresh fails;
  /// the session (and secure storage) is wiped only when the server rejects
  /// the refresh token — a network failure keeps it for a later retry.
  Future<bool> tryRefresh() async {
    final token = state.refreshToken;
    if (token == null) return false;
    try {
      final tokens = await ref.read(authRepositoryProvider).refresh(token);
      await signIn(tokens);
      return true;
    } on ApiException catch (error) {
      if (error.statusCode != 0) await _clearSession();
      return false;
    } catch (_) {
      await _clearSession();
      return false;
    }
  }

  Future<void> signOut() async {
    final token = state.refreshToken;
    if (token != null) {
      // Best-effort server-side revocation while the access token is still
      // available; the local session is cleared either way.
      try {
        await ref.read(authRepositoryProvider).logout(token);
      } catch (_) {}
    }
    await _clearSession();
  }

  Future<void> _clearSession() async {
    state = const SessionState();
    try {
      await ref.read(tokenStoreProvider).clear();
    } catch (_) {}
  }
}

final sessionControllerProvider =
    NotifierProvider<SessionController, SessionState>(SessionController.new);