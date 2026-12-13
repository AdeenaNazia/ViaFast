import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/error_view.dart';
import '../../../core/widgets/loading_view.dart';
import '../../../core/widgets/responsive.dart';
import '../application/student_providers.dart';
import 'student_app_bar.dart';
import 'student_dashboard_screen.dart' show NotificationTile, errorMessage;

/// Full notification list with cursor pagination. Read state is read-only —
/// the mark-read endpoints are deferred on the API.
class StudentNotificationsScreen extends ConsumerWidget {
  const StudentNotificationsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifications = ref.watch(notificationsListProvider);
    return Scaffold(
      appBar: const StudentAppBar('Notifications'),
      body: SafeArea(
        child: ResponsiveCenter(
          child: notifications.when(
            loading: () =>
                const LoadingView(message: 'Loading notifications…'),
            error: (error, _) => ErrorView(
              message: errorMessage(error),
              onRetry: () => ref.invalidate(notificationsListProvider),
            ),
            data: (state) => state.items.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(AppSpacing.lg),
                      child: Text(
                        'No notifications right now.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView(
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.md),
                    children: [
                      AppCard(
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md,
                            vertical: AppSpacing.xs),
                        child: Column(
                          children: [
                            for (final item in state.items)
                              NotificationTile(item: item),
                          ],
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      if (state.hasMore)
                        AppButton(
                          label: 'Load more',
                          variant: AppButtonVariant.secondary,
                          isLoading: state.isLoadingMore,
                          onPressed: () => ref
                              .read(notificationsListProvider.notifier)
                              .loadMore(),
                        ),
                      const SizedBox(height: AppSpacing.xl),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}