import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_spacing.dart';

/// Shown only while the stored session is being restored at startup, so the
/// app never flashes the welcome or login screen for a signed-in student.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.directions_bus_filled,
              size: 56,
              color: AppColors.brand,
            ),
            const SizedBox(height: AppSpacing.md),
            Text('ViaFast', style: theme.textTheme.displaySmall),
            const SizedBox(height: AppSpacing.lg),
            const SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              'Restoring your session…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}