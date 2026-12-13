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
import 'student_dashboard_screen.dart' show HistoryTile, errorMessage;

/// Full ride history with cursor pagination ("Load more").
class StudentHistoryScreen extends ConsumerWidget {
  const StudentHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(historyListProvider);
    return Scaffold(
      appBar: const StudentAppBar('Ride History'),
      body: SafeArea(
        child: ResponsiveCenter(
          child: history.when(
            loading: () => const LoadingView(message: 'Loading your rides…'),
            error: (error, _) => ErrorView(
              message: errorMessage(error),
              onRetry: () => ref.invalidate(historyListProvider),
            ),
            data: (state) => state.items.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(AppSpacing.lg),
                      child: Text(
                        'No rides yet. Trips you board will appear here.',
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
                              HistoryTile(item: item),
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
                              .read(historyListProvider.notifier)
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