import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// Safe identity fields returned by login/refresh (api-contract §3).
class AuthUser {
  const AuthUser({
    required this.id,
    required this.email,
    required this.primaryRole,
    required this.displayName,
    this.avatarUrl,
  });

  final String id;
  final String email;
  final String primaryRole;
  final String displayName;
  final String? avatarUrl;

  factory AuthUser.fromJson(Map<String, dynamic> json) => AuthUser(
        id: json['id'] as String,
        email: json['email'] as String,
        primaryRole: json['primaryRole'] as String,
        displayName: (json['displayName'] as String?) ?? '',
        avatarUrl: json['avatarUrl'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'email': email,
        'primaryRole': primaryRole,
        'displayName': displayName,
        'avatarUrl': avatarUrl,
      };
}

class AuthTokens {
  const AuthTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresIn,
    required this.user,
  });

  final String accessToken;
  final String refreshToken;
  final int expiresIn;
  final AuthUser user;

  factory AuthTokens.fromJson(Map<String, dynamic> json) => AuthTokens(
        accessToken: json['accessToken'] as String,
        refreshToken: json['refreshToken'] as String,
        expiresIn: (json['expiresIn'] as num?)?.toInt() ?? 0,
        user: AuthUser.fromJson(json['user'] as Map<String, dynamic>),
      );
}

/// The three auth operations against the real API. Login and refresh are
/// public calls; logout is authenticated and best-effort.
class AuthRepository {
  const AuthRepository(this._client);

  final ApiClient _client;

  Future<AuthTokens> login(String identifier, String password) async {
    final json = await _client.postJson(
      '/auth/login',
      body: {'identifier': identifier, 'password': password},
      authenticated: false,
    );
    return AuthTokens.fromJson(json);
  }

  Future<AuthTokens> refresh(String refreshToken) async {
    final json = await _client.postJson(
      '/auth/refresh',
      body: {'refreshToken': refreshToken},
      authenticated: false,
    );
    return AuthTokens.fromJson(json);
  }

  Future<void> logout(String? refreshToken) async {
    await _client.postJson(
      '/auth/logout',
      body: refreshToken == null ? null : {'refreshToken': refreshToken},
    );
  }
}

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(ref.watch(apiClientProvider)),
);