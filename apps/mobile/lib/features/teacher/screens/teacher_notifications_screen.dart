import 'dart:async';

import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:go_router/go_router.dart';
import 'package:tms_mobile/core/network/api_client.dart';
import 'package:tms_mobile/core/notifications/push_notification_service.dart';
import 'package:tms_mobile/shared/widgets/notification_format.dart';
import 'package:tms_mobile/features/student/data/student_id_calendar_notifications_repository.dart';
import 'package:tms_mobile/features/teacher/widgets/teacher_navigation.dart';

class TeacherNotificationsScreen extends StatefulWidget {
  const TeacherNotificationsScreen({super.key});

  @override
  State<TeacherNotificationsScreen> createState() =>
      _TeacherNotificationsScreenState();
}

class _TeacherNotificationsScreenState
    extends State<TeacherNotificationsScreen> {
  List<PersistentNotification>? _items;
  String? _error;
  bool _unreadOnly = false;
  StreamSubscription<PushMessage>? _pushes;

  @override
  void initState() {
    super.initState();
    _load();
    // Pushes received while the inbox is open appear without a refresh.
    _pushes = PushNotifications.received.listen((_) => _load());
  }

  @override
  void dispose() {
    _pushes?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _error = null);
    try {
      final response = await ApiClient.instance.dio.get<dynamic>(
          '/api/notifications',
          queryParameters: {'pageSize': 50});
      final body = response.data;
      if (body is! Map<String, dynamic>) throw StateError('Invalid response');
      final page = PersistentNotificationPage.fromJson(body);
      if (mounted) setState(() => _items = page.items);
    } on DioException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load notifications.');
    }
  }

  Future<void> _markRead(PersistentNotification item) async {
    if (!item.unread) return;
    try {
      await ApiClient.instance.dio.post<dynamic>(
          '/api/notifications/${Uri.encodeComponent(item.id)}/read');
      await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Read status did not sync. Retry when connected.')));
    }
  }

  Future<void> _markAllRead() async {
    try {
      await ApiClient.instance.dio.post<dynamic>('/api/notifications/read-all');
      await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Read status did not sync. Retry mark-all when connected.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return TeacherPortalScaffold(
      title: 'Notifications',
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            Row(children: [
              Expanded(
                child: Text('School updates',
                    style: Theme.of(context).textTheme.headlineSmall),
              ),
              // Only offered while something is unread.
              if (items?.any((item) => item.unread) == true)
                TextButton.icon(
                  onPressed: _markAllRead,
                  icon: const Icon(Icons.done_all),
                  label: const Text('Mark all read'),
                ),
            ]),
            const Text(
                'Calendar events, meeting requests, messages, class updates and institution announcements appear here.'),
            const SizedBox(height: 12),
            if (items != null)
              NotificationFilterChips(
                unreadOnly: _unreadOnly,
                unreadCount: items.where((item) => item.unread).length,
                onChanged: (value) => setState(() => _unreadOnly = value),
              ),
            const SizedBox(height: 12),
            if (items == null && _error == null)
              const Center(child: CircularProgressIndicator())
            else if (_error != null)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.cloud_off_outlined),
                  title: const Text('Could not load notifications'),
                  subtitle: Text(_error!),
                  trailing: IconButton(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh),
                  ),
                ),
              )
            else if (items!.isEmpty)
              const Card(
                child: ListTile(
                  leading: Icon(Icons.notifications_none),
                  title: Text('You are all caught up'),
                  subtitle:
                      Text('New push notifications will also be saved here.'),
                ),
              )
            else if (_unreadOnly && !items.any((item) => item.unread))
              const Card(
                child: ListTile(
                  leading: Icon(Icons.mark_email_read_outlined),
                  title: Text('All caught up'),
                  subtitle: Text('No unread notifications.'),
                ),
              )
            else
              // One list, newest first.
              ...([...items.where((item) => !_unreadOnly || item.unread)]
                    ..sort((a, b) => notificationSortKey(b.createdAt)
                        .compareTo(notificationSortKey(a.createdAt))))
                  .map((item) => Card(
                  color: item.unread
                      ? Theme.of(context).colorScheme.primaryContainer
                      : null,
                  child: ListTile(
                    leading: Icon(notificationCategoryIcon(item.category,
                        unread: item.unread)),
                    title: Text(
                      item.title,
                      style: item.unread
                          ? const TextStyle(fontWeight: FontWeight.w600)
                          : null,
                    ),
                    subtitle: Text(
                        '${item.body}\n${formatNotificationTime(item.createdAt)}'),
                    isThreeLine: true,
                    onTap: () async {
                      await _markRead(item);
                      if (context.mounted &&
                          item.destination.startsWith('/teacher/')) {
                        context.push(item.destination);
                      }
                    },
                  ),
                )),
          ],
        ),
      ),
    );
  }
}
