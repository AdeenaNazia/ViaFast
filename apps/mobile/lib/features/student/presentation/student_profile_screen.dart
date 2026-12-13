import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_spacing.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/error_view.dart';
import '../../../core/widgets/loading_view.dart';
import '../../../core/widgets/responsive.dart';
import '../../../core/widgets/status_indicator.dart';
import '../../authentication/application/session_controller.dart';
import '../application/student_providers.dart';
import 'student_app_bar.dart';
import 'student_dashboard_screen.dart' show errorMessage;

/// The signed-in student's own profile, exactly as `GET /me` reports it.
/// Editing is deferred on the API (`PATCH /me`), so this is read-only.
class StudentProfileScreen extends ConsumerWidget {
  const StudentProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(studentMeProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: const StudentAppBar('Profile'),
      body: SafeArea(
        child: ResponsiveCenter(
          child: me.when(
            loading: () => const LoadingView(message: 'Loading your profile…'),
            error: (error, _) => ErrorView(
              message: errorMessage(error),
              onRetry: () => ref.invalidate(studentMeProvider),
            ),
            data: (data) {
              final student = data.student;
              final enrollment = student == null
                  ? null
                  : enrollmentStyle(student.enrollmentStatus);
              return ListView(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                children: [
                  Center(
                    child: CircleAvatar(
                      radius: 40,
                      backgroundColor: theme.colorScheme.primaryContainer,
                      child: Text(
                        _initials(data.user.displayName),
                        style: theme.textTheme.headlineMedium?.copyWith(
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Center(
                    child: Text(
                      data.user.displayName,
                      style: theme.textTheme.headlineMedium,
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Account', style: theme.textTheme.titleMedium),
                        const SizedBox(height: AppSpacing.sm),
                        _ProfileRow(
                            icon: Icons.email_outlined,
                            label: 'Email',
                            value: data.user.email),
                        const SizedBox(height: AppSpacing.sm),
                        _ProfileRow(
                            icon: Icons.verified_user_outlined,
                            label: 'Account status',
                            value: data.user.status),
                        const SizedBox(height: AppSpacing.sm),
                        _ProfileRow(
                            icon: Icons.school_outlined,
                            label: 'Role',
                            value: data.user.primaryRole),
                      ],
                    ),
                  ),
                  if (student != null) ...[
                    const SizedBox(height: AppSpacing.md),
                    AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Student record',
                              style: theme.textTheme.titleMedium),
                          const SizedBox(height: AppSpacing.sm),
                          _ProfileRow(
                              icon: Icons.badge_outlined,
                              label: 'Student number',
                              value: student.studentNumber),
                          const SizedBox(height: AppSpacing.sm),
                          _ProfileRow(
                              icon: Icons.person_outline,
                              label: 'Full name',
                              value: student.fullName),
                          const SizedBox(height: AppSpacing.sm),
                          if (enrollment != null)
                            Row(
                              children: [
                                Icon(Icons.how_to_reg_outlined,
                                    size: 20,
                                    color: theme.colorScheme.primary),
                                const SizedBox(width: AppSpacing.sm),
                                SizedBox(
                                  width: 110,
                                  child: Text(
                                    'Enrollment',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color:
                                          theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                StatusIndicator(
                                  label: enrollment.label,
                                  icon: enrollment.icon,
                                  tone: enrollment.tone,
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                  AppButton(
                    label: 'Sign out',
                    icon: Icons.logout,
                    variant: AppButtonVariant.secondary,
                    onPressed: () async {
                      await ref
                          .read(sessionControllerProvider.notifier)
                          .signOut();
                      if (context.mounted) context.go('/login');
                    },
                  ),
                  const SizedBox(height: AppSpacing.xl),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static String _initials(String name) {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }
}

class _ProfileRow extends StatelessWidget {
  const _ProfileRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: theme.colorScheme.primary),
        const SizedBox(width: AppSpacing.sm),
        SizedBox(
          width: 110,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
      ],
    );
  }
}