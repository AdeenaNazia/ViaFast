import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import 'student_models.dart';

/// Read-only access to the four implemented Student endpoints. Identity is
/// resolved server-side from the bearer token; no student id is ever sent.
class StudentRepository {
  const StudentRepository(this._client);

  final ApiClient _client;

  Future<MeResponse> fetchMe() async =>
      MeResponse.fromJson(await _client.getJson('/me'));

  Future<RideResponse> fetchRide() async =>
      RideResponse.fromJson(await _client.getJson('/me/ride'));

  Future<HistoryPage> fetchHistory({int limit = 20, String? cursor}) async {
    final json = await _client.getJson('/me/ride/history', query: {
      'limit': '$limit',
      'cursor': ?cursor,
    });
    return HistoryPage.fromJson(json);
  }

  Future<NotificationsPage> fetchNotifications({
    int limit = 20,
    String? cursor,
  }) async {
    final json = await _client.getJson('/me/notifications', query: {
      'limit': '$limit',
      'cursor': ?cursor,
    });
    return NotificationsPage.fromJson(json);
  }
}

final studentRepositoryProvider = Provider<StudentRepository>(
  (ref) => StudentRepository(ref.watch(apiClientProvider)),
);