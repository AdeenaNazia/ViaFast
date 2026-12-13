import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/config/env.dart';
import '../features/authentication/application/session_controller.dart';
import '../features/authentication/presentation/login_screen.dart';
import '../features/authentication/presentation/splash_screen.dart';
import '../features/authentication/presentation/welcome_screen.dart';
import '../features/driver/presentation/driver_shell.dart';
import '../features/parent/presentation/parent_shell.dart';
import '../features/role_preview/presentation/role_preview_screen.dart';
import '../features/student/presentation/student_dashboard_screen.dart';
import '../features/student/presentation/student_history_screen.dart';
import '../features/student/presentation/student_notifications_screen.dart';
import '../features/student/presentation/student_profile_screen.dart';
import '../features/student/presentation/student_ride_screen.dart';
import '../features/student/presentation/student_shell.dart';

/// Routes that only make sense during development (placeholder previews).
const Set<String> devOnlyRoutes = {'/preview', '/student', '/parent', '/driver'};

/// Real, authenticated student surfaces (available in every flavor).
const Set<String> studentRoutes = {
  '/student/home',
  '/student/ride',
  '/student/history',
  '/student/notifications',
  '/student/profile',
};

/// Gates development-only screens so they can never be reached in a prod
/// build, and authenticated student screens so they require a session.
/// While the stored session is being restored everything routes to the
/// splash so the app never flashes the wrong screen at startup.
/// Exposed as a pure function so it can be unit-tested without a widget tree.
String? guardRedirect(
  EnvConfig env,
  String location, {
  bool isAuthenticated = false,
  bool isRestoring = false,
}) {
  if (!env.isDev && devOnlyRoutes.contains(location)) return '/';
  if (isRestoring) return location == '/splash' ? null : '/splash';
  if (location == '/splash') return isAuthenticated ? '/student/home' : '/';
  if (studentRoutes.contains(location) && !isAuthenticated) return '/login';
  if (location == '/login' && isAuthenticated) return '/student/home';
  return null;
}

GoRouter buildRouter({
  required EnvConfig env,
  bool Function() isAuthenticated = _neverAuthenticated,
  bool Function() isRestoring = _neverRestoring,
}) {
  return GoRouter(
    initialLocation: '/',
    redirect: (context, state) => guardRedirect(
      env,
      state.matchedLocation,
      isAuthenticated: isAuthenticated(),
      isRestoring: isRestoring(),
    ),
    routes: [
      GoRoute(
        path: '/',
        name: 'welcome',
        builder: (context, state) => const WelcomeScreen(),
      ),
      GoRoute(
        path: '/splash',
        name: 'splash',
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/login',
        name: 'login',
        builder: (context, state) => const LoginScreen(),
      ),
      GoRoute(
        path: '/preview',
        name: 'preview',
        builder: (context, state) => const RolePreviewScreen(),
      ),
      GoRoute(
        path: '/student',
        name: 'student',
        builder: (context, state) => const StudentShell(),
      ),
      GoRoute(
        path: '/student/home',
        name: 'student-home',
        builder: (context, state) => const StudentDashboardScreen(),
      ),
      GoRoute(
        path: '/student/ride',
        name: 'student-ride',
        builder: (context, state) => const StudentRideScreen(),
      ),
      GoRoute(
        path: '/student/history',
        name: 'student-history',
        builder: (context, state) => const StudentHistoryScreen(),
      ),
      GoRoute(
        path: '/student/notifications',
        name: 'student-notifications',
        builder: (context, state) => const StudentNotificationsScreen(),
      ),
      GoRoute(
        path: '/student/profile',
        name: 'student-profile',
        builder: (context, state) => const StudentProfileScreen(),
      ),
      GoRoute(
        path: '/parent',
        name: 'parent',
        builder: (context, state) => const ParentShell(),
      ),
      GoRoute(
        path: '/driver',
        name: 'driver',
        builder: (context, state) => const DriverShell(),
      ),
    ],
  );
}

bool _neverAuthenticated() => false;
bool _neverRestoring() => false;

final goRouterProvider = Provider<GoRouter>((ref) {
  final env = ref.watch(envConfigProvider);
  final router = buildRouter(
    env: env,
    isAuthenticated: () => ref.read(sessionControllerProvider).isAuthenticated,
    isRestoring: () => ref.read(sessionControllerProvider).isRestoring,
  );
  // Re-run redirects whenever the session appears or disappears.
  ref.listen(sessionControllerProvider, (_, _) => router.refresh());
  return router;
});