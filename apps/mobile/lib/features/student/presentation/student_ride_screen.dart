import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_spacing.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/error_view.dart';
import '../../../core/widgets/loading_view.dart';
import '../../../core/widgets/responsive.dart';
import '../../../core/widgets/status_indicator.dart';
import '../application/student_providers.dart';
import '../data/student_models.dart';
import 'student_app_bar.dart';
import 'student_dashboard_screen.dart' show errorMessage;

/// Full detail of the current ride: term, assignment window, the complete
/// ordered stop list with pickup/drop markers, and today's trips.
class StudentRideScreen extends ConsumerWidget {
  const StudentRideScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ride = ref.watch(studentRideProvider);
    return Scaffold(
      appBar: const StudentAppBar('My Ride'),
      body: SafeArea(
        child: ResponsiveCenter(
          child: ride.when(
            loading: () => const LoadingView(message: 'Loading your ride…'),
            error: (error, _) => ErrorView(
              message: errorMessage(error),
              onRetry: () => ref.invalidate(studentRideProvider),
            ),
            data: (data) => ListView(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              children: [
                if (data.assignment == null)
                  const AppCard(
                    child: Padding(
                      padding: EdgeInsets.all(AppSpacing.md),
                      child: Text(
                        'No active assignment for the current term. Contact '
                        'the transport office to request a seat.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                else ...[
                  _AssignmentHeader(ride: data),
                  const SizedBox(height: AppSpacing.md),
                  if (data.inboundTrip != null) ...[
                    _TripCard(trip: data.inboundTrip!),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  if (data.returnTrip != null) ...[
                    _TripCard(trip: data.returnTrip!),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  _StopsCard(ride: data),
                ],
                const SizedBox(height: AppSpacing.xl),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AssignmentHeader extends StatelessWidget {
  const _AssignmentHeader({required this.ride});

  final RideResponse ride;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final assignment = ride.assignment!;
    final route = assignment.route;
    final color = parseHexColor(route.colorHex) ?? theme.colorScheme.primary;
    final journey = journeyStatusStyle(ride.journeyStatus);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm + 2, vertical: 6),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                child: Text(route.code,
                    style: theme.textTheme.labelLarge
                        ?.copyWith(color: Colors.white)),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(route.name, style: theme.textTheme.titleLarge),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              StatusIndicator(
                  label: journey.label, icon: journey.icon, tone: journey.tone),
              if (ride.term != null)
                StatusIndicator(
                  label: '${ride.term!.name} (${ride.term!.code})',
                  icon: Icons.school_outlined,
                  tone: StatusTone.neutral,
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Effective ${formatServiceDate(assignment.effectiveFrom ?? '')}'
            '${assignment.effectiveTo == null ? ' · open-ended' : ' → ${formatServiceDate(assignment.effectiveTo!)}'}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _TripCard extends StatelessWidget {
  const _TripCard({required this.trip});

  final RideTrip trip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = tripStatusStyle(trip.status);
    final isInbound = trip.direction == 'INBOUND';
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(isInbound ? Icons.school_outlined : Icons.home_outlined,
                  color: theme.colorScheme.primary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  isInbound ? 'Inbound · to campus' : 'Return · to home',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              StatusIndicator(
                  label: status.label, icon: status.icon, tone: status.tone),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            formatServiceDate(trip.serviceDate) +
                (trip.delayMinutes > 0
                    ? ' · ${trip.delayMinutes} min late'
                    : ' · on schedule'),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            trip.vehicle == null
                ? 'Vehicle not assigned yet'
                : 'Bus ${trip.vehicle!.plateNumber} · ${trip.vehicle!.vehicleType == 'COASTER' ? 'Coaster' : 'Bus'}'
                    '${trip.vehicle!.seatCapacity == null ? '' : ' · ${trip.vehicle!.seatCapacity} seats'}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (trip.driver != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Driver: ${trip.driver!.fullName}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StopsCard extends StatelessWidget {
  const _StopsCard({required this.ride});

  final RideResponse ride;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final assignment = ride.assignment!;
    final stops = assignment.route.stops;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Route stops', style: theme.textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          for (final stop in stops)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 28,
                    child: Text(
                      '${stop.sequence}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(stop.name, style: theme.textTheme.bodyMedium),
                  ),
                  if (stop.id == assignment.pickupStop.id)
                    const StatusIndicator(
                      label: 'Pickup',
                      icon: Icons.location_on_outlined,
                      tone: StatusTone.info,
                    )
                  else if (stop.id == assignment.dropStop.id)
                    const StatusIndicator(
                      label: 'Drop-off',
                      icon: Icons.flag_outlined,
                      tone: StatusTone.ok,
                    )
                  else if (stop.scheduledInboundTime != null)
                    Text(
                      formatClock(stop.scheduledInboundTime!),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}