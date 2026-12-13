import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_spacing.dart';
import '../../../core/api/api_client.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/error_view.dart';
import '../../../core/widgets/loading_view.dart';
import '../../../core/widgets/responsive.dart';
import '../../../core/widgets/status_indicator.dart';
import '../../authentication/application/session_controller.dart';
import '../application/student_providers.dart';
import '../data/student_models.dart';

/// The signed-in Student's home: identity, today's ride, quick actions, and
/// recent history/notifications — all from the real API, each section with its
/// own loading/empty/error state. No simulated tracking: live bus position
/// arrives later via dedicated GPS hardware.
class StudentDashboardScreen extends ConsumerWidget {
  const StudentDashboardScreen({super.key});

  Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(studentMeProvider);
    ref.invalidate(studentRideProvider);
    ref.invalidate(recentHistoryProvider);
    ref.invalidate(recentNotificationsProvider);
    await Future.wait([
      ref.read(studentRideProvider.future).catchError((_) => _emptyRide()),
      ref.read(studentMeProvider.future).catchError((_) => _emptyMe()),
    ]);
  }

  static RideResponse _emptyRide() => const RideResponse(
        student: MeStudent(
            id: '', studentNumber: '', fullName: '', enrollmentStatus: ''),
        journeyStatus: null,
      );

  static MeResponse _emptyMe() => const MeResponse(
        user: MeUser(
            id: '', email: '', primaryRole: 'STUDENT', displayName: '', status: ''),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(studentMeProvider);
    final ride = ref.watch(studentRideProvider);
    final history = ref.watch(recentHistoryProvider);
    final notifications = ref.watch(recentNotificationsProvider);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(Icons.directions_bus_rounded,
                color: Theme.of(context).colorScheme.primary, size: 26),
            const SizedBox(width: AppSpacing.sm),
            const Text('ViaFast'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => _refresh(ref),
          ),
          IconButton(
            tooltip: 'Sign out',
            icon: const Icon(Icons.logout),
            onPressed: () async {
              await ref.read(sessionControllerProvider.notifier).signOut();
              if (context.mounted) context.go('/login');
            },
          ),
          const SizedBox(width: AppSpacing.sm),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () => _refresh(ref),
          child: ResponsiveCenter(
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              children: [
                _GreetingSection(me: me),
                const SizedBox(height: AppSpacing.md),
                _RideSection(ride: ride, onRetry: () => ref.invalidate(studentRideProvider)),
                const SizedBox(height: AppSpacing.lg),
                const _QuickActions(),
                const SizedBox(height: AppSpacing.lg),
                _RecentHistorySection(
                  history: history,
                  onRetry: () => ref.invalidate(recentHistoryProvider),
                ),
                const SizedBox(height: AppSpacing.lg),
                _RecentNotificationsSection(
                  notifications: notifications,
                  onRetry: () => ref.invalidate(recentNotificationsProvider),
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

String errorMessage(Object error) {
  if (error is ApiException) return error.message;
  return 'Something went wrong. Please try again.';
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.actionLabel, this.onAction});

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(title, style: Theme.of(context).textTheme.titleLarge),
        ),
        if (actionLabel != null)
          TextButton(onPressed: onAction, child: Text(actionLabel!)),
      ],
    );
  }
}

class _GreetingSection extends StatelessWidget {
  const _GreetingSection({required this.me});

  final AsyncValue<MeResponse> me;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return me.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: LoadingView(message: 'Loading your profile…'),
      ),
      error: (error, _) => ErrorView(message: errorMessage(error)),
      data: (data) {
        final student = data.student;
        final name = (student?.fullName.isNotEmpty ?? false)
            ? student!.fullName
            : data.user.displayName;
        final firstName = name.isEmpty ? 'Student' : name.split(' ').first;
        final enrollment = student == null
            ? null
            : enrollmentStyle(student.enrollmentStatus);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Hi, $firstName', style: theme.textTheme.displaySmall),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Your campus transport at a glance.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (student != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  StatusIndicator(
                    label: 'Student ${student.studentNumber}',
                    icon: Icons.badge_outlined,
                    tone: StatusTone.info,
                  ),
                  if (enrollment != null)
                    StatusIndicator(
                      label: enrollment.label,
                      icon: enrollment.icon,
                      tone: enrollment.tone,
                    ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

class _RideSection extends StatelessWidget {
  const _RideSection({required this.ride, required this.onRetry});

  final AsyncValue<RideResponse> ride;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionHeader(
          title: "Today's ride",
          actionLabel: 'Details',
          onAction: () => context.push('/student/ride'),
        ),
        const SizedBox(height: AppSpacing.sm),
        ride.when(
          loading: () => const AppCard(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: LoadingView(message: 'Loading your ride…'),
            ),
          ),
          error: (error, _) => AppCard(
            child: ErrorView(
              title: 'Ride unavailable',
              message: error is ApiException && error.isForbidden
                  ? 'Transport information is unavailable while your enrollment is not active. Contact the transport office if you believe this is a mistake.'
                  : errorMessage(error),
              onRetry: onRetry,
            ),
          ),
          data: (data) => data.assignment == null
              ? const _NoAssignmentCard()
              : _RideCard(ride: data),
        ),
      ],
    );
  }
}

class _NoAssignmentCard extends StatelessWidget {
  const _NoAssignmentCard();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppCard(
      child: Column(
        children: [
          Icon(Icons.route_outlined,
              size: 40, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: AppSpacing.sm),
          Text('No active assignment', style: theme.textTheme.titleMedium),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'You are not assigned to a route for the current term. '
            'Contact the transport office to request a seat.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _RideCard extends StatelessWidget {
  const _RideCard({required this.ride});

  final RideResponse ride;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final assignment = ride.assignment!;
    final route = assignment.route;
    final routeColor = parseHexColor(route.colorHex) ?? theme.colorScheme.primary;
    final journey = journeyStatusStyle(ride.journeyStatus);
    final trip = ride.inboundTrip ?? ride.returnTrip;
    final vehicle = trip?.vehicle;

    return AppCard(
      onTap: () => context.push('/student/ride'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm + 2, vertical: 6),
                decoration: BoxDecoration(
                  color: routeColor,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                child: Text(
                  route.code,
                  style: theme.textTheme.labelLarge
                      ?.copyWith(color: Colors.white),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  route.name,
                  style: theme.textTheme.titleMedium,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              StatusIndicator(
                label: journey.label,
                icon: journey.icon,
                tone: journey.tone,
              ),
              if (ride.term != null)
                StatusIndicator(
                  label: ride.term!.name,
                  icon: Icons.school_outlined,
                  tone: StatusTone.neutral,
                ),
            ],
          ),
          const Divider(height: AppSpacing.lg),
          _InfoRow(
            icon: Icons.directions_bus_outlined,
            label: 'Assigned bus',
            value: vehicle == null
                ? 'Not assigned yet'
                : '${vehicle.plateNumber} · ${vehicle.vehicleType == 'COASTER' ? 'Coaster' : 'Bus'}',
          ),
          const SizedBox(height: AppSpacing.sm),
          _InfoRow(
            icon: Icons.location_on_outlined,
            label: 'Pickup',
            value: assignment.pickupStop.scheduledInboundTime == null
                ? assignment.pickupStop.name
                : '${assignment.pickupStop.name} · ${formatClock(assignment.pickupStop.scheduledInboundTime!)}',
          ),
          const SizedBox(height: AppSpacing.sm),
          _InfoRow(
            icon: Icons.flag_outlined,
            label: 'Drop-off',
            value: assignment.dropStop.name,
          ),
          if (trip != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _InfoRow(
              icon: trip.direction == 'INBOUND'
                  ? Icons.arrow_forward
                  : Icons.arrow_back,
              label: trip.direction == 'INBOUND' ? 'Inbound trip' : 'Return trip',
              value: tripStatusStyle(trip.status).label +
                  (trip.delayMinutes > 0
                      ? ' · ${trip.delayMinutes} min late'
                      : ''),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Icon(Icons.sensors_off_outlined,
                  size: 16, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: AppSpacing.xs + 2),
              Expanded(
                child: Text(
                  'Live bus tracking arrives with the onboard GPS rollout.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.icon, required this.label, required this.value});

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
          width: 92,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Text(value, style: theme.textTheme.bodyMedium),
        ),
      ],
    );
  }
}

class _QuickActions extends StatelessWidget {
  const _QuickActions();

  static const List<({IconData icon, String label, String route})> _actions = [
    (icon: Icons.directions_bus_outlined, label: 'My Ride', route: '/student/ride'),
    (icon: Icons.history, label: 'Ride History', route: '/student/history'),
    (icon: Icons.notifications_outlined, label: 'Notifications', route: '/student/notifications'),
    (icon: Icons.person_outline, label: 'Profile', route: '/student/profile'),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionHeader(title: 'Quick actions'),
        const SizedBox(height: AppSpacing.sm),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 480 ? 4 : 2;
            return GridView.count(
              crossAxisCount: columns,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: AppSpacing.sm,
              crossAxisSpacing: AppSpacing.sm,
              childAspectRatio: 1.3,
              children: [
                for (final action in _actions)
                  AppCard(
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    onTap: () => context.push(action.route),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(action.icon,
                            size: 28,
                            color: Theme.of(context).colorScheme.primary),
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          action.label,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _RecentHistorySection extends StatelessWidget {
  const _RecentHistorySection({required this.history, required this.onRetry});

  final AsyncValue<HistoryPage> history;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionHeader(
          title: 'Recent rides',
          actionLabel: 'View all',
          onAction: () => context.push('/student/history'),
        ),
        const SizedBox(height: AppSpacing.sm),
        history.when(
          loading: () => const AppCard(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: LoadingView(),
            ),
          ),
          error: (error, _) => AppCard(
            child: ErrorView(message: errorMessage(error), onRetry: onRetry),
          ),
          data: (page) => page.data.isEmpty
              ? const _EmptyCard(
                  icon: Icons.history,
                  message: 'No rides yet. Your boarded trips will appear here.',
                )
              : AppCard(
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                  child: Column(
                    children: [
                      for (final item in page.data.take(3))
                        HistoryTile(item: item),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

class _RecentNotificationsSection extends StatelessWidget {
  const _RecentNotificationsSection({
    required this.notifications,
    required this.onRetry,
  });

  final AsyncValue<NotificationsPage> notifications;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionHeader(
          title: 'Notifications',
          actionLabel: 'View all',
          onAction: () => context.push('/student/notifications'),
        ),
        const SizedBox(height: AppSpacing.sm),
        notifications.when(
          loading: () => const AppCard(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: LoadingView(),
            ),
          ),
          error: (error, _) => AppCard(
            child: ErrorView(message: errorMessage(error), onRetry: onRetry),
          ),
          data: (page) => page.data.isEmpty
              ? const _EmptyCard(
                  icon: Icons.notifications_none,
                  message: 'No notifications right now.',
                )
              : AppCard(
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                  child: Column(
                    children: [
                      for (final item in page.data.take(3))
                        NotificationTile(item: item),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppCard(
      child: Row(
        children: [
          Icon(icon, size: 24, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared list tile for a history entry (dashboard + full history screen).
class HistoryTile extends StatelessWidget {
  const HistoryTile({super.key, required this.item});

  final HistoryItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final outcome = outcomeStyle(item.outcome);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        item.direction == 'INBOUND' ? Icons.school_outlined : Icons.home_outlined,
        color: theme.colorScheme.primary,
      ),
      title: Text(
        '${item.routeCode} · ${item.direction == 'INBOUND' ? 'To campus' : 'Return'}',
        style: theme.textTheme.titleMedium,
      ),
      subtitle: Text(
        formatServiceDate(item.serviceDate) +
            (item.pickupStopName == null ? '' : ' · ${item.pickupStopName}'),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: StatusIndicator(
        label: outcome.label,
        icon: outcome.icon,
        tone: outcome.tone,
      ),
    );
  }
}

/// Shared list tile for a notification (dashboard + full list screen).
class NotificationTile extends StatelessWidget {
  const NotificationTile({super.key, required this.item});

  final NotificationItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final severity = severityStyle(item.severity);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(severity.icon,
          color: severity.tone == StatusTone.danger
              ? theme.colorScheme.error
              : theme.colorScheme.primary),
      title: Text(
        item.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: item.read ? FontWeight.w500 : FontWeight.w700,
        ),
      ),
      subtitle: Text(
        item.body,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            formatRelative(item.createdAt),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (!item.read) ...[
            const SizedBox(height: AppSpacing.xs),
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                shape: BoxShape.circle,
              ),
            ),
          ],
        ],
      ),
    );
  }
}