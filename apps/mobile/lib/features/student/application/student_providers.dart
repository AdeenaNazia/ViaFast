import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/student_models.dart';
import '../data/student_repository.dart';

/// Dashboard sections load independently so one failing endpoint never blanks
/// the whole screen. Refresh = invalidate; each section re-fetches on watch.
final studentMeProvider = FutureProvider<MeResponse>(
  (ref) => ref.watch(studentRepositoryProvider).fetchMe(),
);

final studentRideProvider = FutureProvider<RideResponse>(
  (ref) => ref.watch(studentRepositoryProvider).fetchRide(),
);

final recentHistoryProvider = FutureProvider<HistoryPage>(
  (ref) => ref.watch(studentRepositoryProvider).fetchHistory(limit: 4),
);

final recentNotificationsProvider = FutureProvider<NotificationsPage>(
  (ref) => ref.watch(studentRepositoryProvider).fetchNotifications(limit: 4),
);

/// Accumulating cursor pagination for the full Ride History screen.
class HistoryListState {
  const HistoryListState({
    required this.items,
    required this.hasMore,
    this.nextCursor,
    this.isLoadingMore = false,
  });

  final List<HistoryItem> items;
  final String? nextCursor;
  final bool hasMore;
  final bool isLoadingMore;
}

class HistoryListController extends AsyncNotifier<HistoryListState> {
  @override
  Future<HistoryListState> build() async {
    final page = await ref.read(studentRepositoryProvider).fetchHistory();
    return HistoryListState(
      items: page.data,
      nextCursor: page.page.nextCursor,
      hasMore: page.page.hasMore,
    );
  }

  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;
    state = AsyncData(HistoryListState(
      items: current.items,
      nextCursor: current.nextCursor,
      hasMore: current.hasMore,
      isLoadingMore: true,
    ));
    try {
      final page = await ref
          .read(studentRepositoryProvider)
          .fetchHistory(cursor: current.nextCursor);
      state = AsyncData(HistoryListState(
        items: [...current.items, ...page.data],
        nextCursor: page.page.nextCursor,
        hasMore: page.page.hasMore,
      ));
    } catch (_) {
      // Keep the loaded pages; the trailing button returns to its idle label.
      state = AsyncData(current);
    }
  }
}

final historyListProvider =
    AsyncNotifierProvider<HistoryListController, HistoryListState>(
  HistoryListController.new,
);

/// Accumulating cursor pagination for the full Notifications screen.
class NotificationsListState {
  const NotificationsListState({
    required this.items,
    required this.hasMore,
    this.nextCursor,
    this.isLoadingMore = false,
  });

  final List<NotificationItem> items;
  final String? nextCursor;
  final bool hasMore;
  final bool isLoadingMore;
}

class NotificationsListController
    extends AsyncNotifier<NotificationsListState> {
  @override
  Future<NotificationsListState> build() async {
    final page =
        await ref.read(studentRepositoryProvider).fetchNotifications();
    return NotificationsListState(
      items: page.data,
      nextCursor: page.page.nextCursor,
      hasMore: page.page.hasMore,
    );
  }

  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;
    state = AsyncData(NotificationsListState(
      items: current.items,
      nextCursor: current.nextCursor,
      hasMore: current.hasMore,
      isLoadingMore: true,
    ));
    try {
      final page = await ref
          .read(studentRepositoryProvider)
          .fetchNotifications(cursor: current.nextCursor);
      state = AsyncData(NotificationsListState(
        items: [...current.items, ...page.data],
        nextCursor: page.page.nextCursor,
        hasMore: page.page.hasMore,
      ));
    } catch (_) {
      state = AsyncData(current);
    }
  }
}

final notificationsListProvider =
    AsyncNotifierProvider<NotificationsListController, NotificationsListState>(
  NotificationsListController.new,
);