import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'auth_repository.dart';

/// The session material persisted between app launches.
class StoredSession {
  const StoredSession({
    required this.accessToken,
    required this.refreshToken,
    required this.user,
  });

  final String accessToken;
  final String refreshToken;
  final AuthUser user;
}

/// Persists tokens in the platform's secure enclave: Keychain on iOS/macOS,
/// EncryptedSharedPreferences on Android, Credential Manager on Windows,
/// libsecret on Linux. Nothing sensitive is ever written to plain storage.
class TokenStore {
  TokenStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  static const _accessKey = 'viafast.accessToken';
  static const _refreshKey = 'viafast.refreshToken';
  static const _userKey = 'viafast.user';

  final FlutterSecureStorage _storage;

  Future<StoredSession?> read() async {
    final access = await _storage.read(key: _accessKey);
    final refresh = await _storage.read(key: _refreshKey);
    final userJson = await _storage.read(key: _userKey);
    if (access == null || refresh == null || userJson == null) return null;
    try {
      return StoredSession(
        accessToken: access,
        refreshToken: refresh,
        user: AuthUser.fromJson(jsonDecode(userJson) as Map<String, dynamic>),
      );
    } catch (_) {
      // Corrupt persisted identity — treat as signed out.
      await clear();
      return null;
    }
  }

  Future<void> write(AuthTokens tokens) async {
    await _storage.write(key: _accessKey, value: tokens.accessToken);
    await _storage.write(key: _refreshKey, value: tokens.refreshToken);
    await _storage.write(key: _userKey, value: jsonEncode(tokens.user.toJson()));
  }

  Future<void> clear() async {
    await _storage.delete(key: _accessKey);
    await _storage.delete(key: _refreshKey);
    await _storage.delete(key: _userKey);
  }
}

final tokenStoreProvider = Provider<TokenStore>((ref) => TokenStore());