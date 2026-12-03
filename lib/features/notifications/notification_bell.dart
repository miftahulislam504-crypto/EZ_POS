import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import 'notifications_data.dart';

/// Bell with the number of unread alerts. Opens the notification centre.
class NotificationBell extends ConsumerWidget {
  const NotificationBell({super.key, this.inverted = false});

  final bool inverted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final count = ref.watch(unreadCountProvider).valueOrNull ?? 0;
    return IconButton(
      tooltip: count > 0 ? '$count unread notifications' : 'Notifications',
      onPressed: () => context.push('/notifications'),
      icon: Badge(
        isLabelVisible: count > 0,
        backgroundColor: c.danger,
        label: Text(count > 99 ? '99+' : '$count'),
        child: Icon(Icons.notifications_none_rounded, color: inverted ? Colors.white : null),
      ),
    );
  }
}
