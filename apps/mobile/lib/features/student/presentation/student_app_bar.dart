import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// App bar for the student sub-screens. Always offers a way back: pops when
/// the screen was pushed from the dashboard, and returns to the dashboard
/// when it was opened directly (deep link, restored route), where there is
/// no stack and the platform back gesture may not exist (web, desktop).
class StudentAppBar extends StatelessWidget implements PreferredSizeWidget {
  const StudentAppBar(this.title, {super.key});

  final String title;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      title: Text(title),
      leading: BackButton(
        onPressed: () {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go('/student/home');
          }
        },
      ),
    );
  }
}
