import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../config/env.dart';
import '../../features/authentication/application/session_controller.dart';

/// A failed API call, normalized from the contract error envelope
/// `{error:{code,message,requestId,details?}}` or a transport failure.
class ApiException implements Exception {
  const ApiException({
    required this.statusCode,
    required this.code,
    required this.message,
  });

  /// 0 when the request never reached the server (offline, timeout, bad host).
  final int statusCode;
  final String code;
  final String message;

  bool get isUnauthenticated => statusCode == 401;
  bool get isForbidden => statusCode == 403;

  @override
  String toString() => 'ApiException($statusCode $code): $message';
}

/// Thin authenticated JSON client for the ViaFast API (`/api/v1`).
///
/// Tokens come from the session at request time — never from the UI. A 401 on
/// an authenticated call triggers exactly one refresh-and-retry; if the
/// refresh fails the session is cleared and the router redirects to sign-in.
class ApiClient {
  ApiClient({
    required String baseUrl,
    required http.Client httpClient,
    required this.accessToken,
    required this.tryRefresh,
  })  : _baseUri = Uri.parse('$baseUrl/api/v1'),
        _http = httpClient;

  static const Duration _timeout = Duration(seconds: 15);

  final Uri _baseUri;
  final http.Client _http;
  final String? Function() accessToken;
  final Future<bool> Function() tryRefresh;

  Future<Map<String, dynamic>> getJson(
    String path, {
    Map<String, String>? query,
    bool authenticated = true,
  }) {
    return _send('GET', path, query: query, authenticated: authenticated);
  }

  Future<Map<String, dynamic>> postJson(
    String path, {
    Map<String, dynamic>? body,
    bool authenticated = true,
  }) {
    return _send('POST', path, body: body, authenticated: authenticated);
  }

  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    required bool authenticated,
    bool isRetry = false,
  }) async {
    final uri = _baseUri.replace(
      path: '${_baseUri.path}$path',
      queryParameters: (query == null || query.isEmpty) ? null : query,
    );
    final headers = <String, String>{'accept': 'application/json'};
    if (body != null) headers['content-type'] = 'application/json';
    if (authenticated) {
      final token = accessToken();
      if (token != null) headers['authorization'] = 'Bearer $token';
    }

    final http.Response response;
    try {
      final request = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) request.body = jsonEncode(body);
      final streamed = await _http.send(request).timeout(_timeout);
      response = await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw const ApiException(
        statusCode: 0,
        code: 'TIMEOUT',
        message: 'The server took too long to respond. Please try again.',
      );
    } catch (_) {
      throw const ApiException(
        statusCode: 0,
        code: 'NETWORK',
        message:
            'Cannot reach the ViaFast server. Check your connection and try again.',
      );
    }

    if (response.statusCode == 401 && authenticated && !isRetry) {
      if (await tryRefresh()) {
        return _send(method, path,
            query: query, body: body, authenticated: true, isRetry: true);
      }
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (response.body.isEmpty) return const <String, dynamic>{};
      return jsonDecode(response.body) as Map<String, dynamic>;
    }
    throw _parseError(response);
  }

  ApiException _parseError(http.Response response) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final error = decoded['error'];
        if (error is Map<String, dynamic>) {
          return ApiException(
            statusCode: response.statusCode,
            code: (error['code'] as String?) ?? 'UNKNOWN',
            message: (error['message'] as String?) ?? 'Request failed.',
          );
        }
      }
    } catch (_) {
      // Non-JSON body (proxy error page etc.) — fall through to the generic.
    }
    return ApiException(
      statusCode: response.statusCode,
      code: 'UNKNOWN',
      message: 'Request failed (${response.statusCode}). Please try again.',
    );
  }
}

final apiClientProvider = Provider<ApiClient>((ref) {
  final env = ref.watch(envConfigProvider);
  final baseUrl = env.apiBaseUrl;
  if (baseUrl == null || baseUrl.isEmpty) {
    throw StateError(
      'No API base URL configured. Pass --dart-define=API_BASE_URL=...',
    );
  }
  final httpClient = http.Client();
  ref.onDispose(httpClient.close);
  return ApiClient(
    baseUrl: baseUrl,
    httpClient: httpClient,
    accessToken: () => ref.read(sessionControllerProvider).accessToken,
    tryRefresh: () => ref.read(sessionControllerProvider.notifier).tryRefresh(),
  );
});