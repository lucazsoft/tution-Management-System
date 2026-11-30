import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:tms_mobile/core/network/api_client.dart';
import 'package:tms_mobile/core/notifications/push_notification_service.dart';
import 'package:tms_mobile/core/theme/app_theme.dart';
import 'package:tms_mobile/features/student/data/student_id_calendar_notifications_repository.dart';
import 'package:tms_mobile/shared/widgets/notification_format.dart';

import '../models/parent_portal.dart';
import '../viewmodels/parent_portal_viewmodel.dart';
import '../widgets/parent_navigation.dart';

/// Maps a parent-portal notice destination (`fees`, `calendar`, …) to its
/// mobile route, or null when the app has no matching screen.
String? parentNoticeRoute(String destination) {
  if (destination.startsWith('/parent/')) return destination;
  return switch (destination) {
    'fees' => '/parent/fees',
    'attendance' => '/parent/attendance',
    'leave' => '/parent/leave',
    'appointments' => '/parent/appointments',
    'calendar' => '/parent/calendar',
    'messages' => '/parent/messages',
    'certificates' || 'academics' => '/parent/academics',
    _ => null,
  };
}

/// Parent inbox: institution updates pushed to this account (calendar
/// events, announcements) plus alerts generated for the selected child.
class ParentNotificationsScreen extends ConsumerStatefulWidget {
  const ParentNotificationsScreen({super.key});

  @override
  ConsumerState<ParentNotificationsScreen> createState() =>
      _ParentNotificationsScreenState();
}

class _ParentNotificationsScreenState
    extends ConsumerState<ParentNotificationsScreen> {
  List<PersistentNotification>? _updates;
  String? _error;
  String? _readError;
  bool _unreadOnly = false;
  StreamSubscription<PushMessage>? _pushes;

  @override
  void initState() {
    super.initState();
    _load();
    // A push arriving while this screen is open shows up immediately.
    _pushes = PushNotifications.received.listen((_) => _load());
  }

  @override
  void dispose() {
    _pushes?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final response = await ApiClient.instance.dio.get<dynamic>(
          StudentNotificationsRepositoryPaths.list,
          queryParameters: {'pageSize': 50});
      final body = response.data;
      if (body is! Map<String, dynamic>) throw StateError('Invalid response');
      final page = PersistentNotificationPage.fromJson(body);
      if (mounted) {
        setState(() {
          _updates = page.items;
          _error = null;
        });
      }
    } on DioException catch (error) {
      if (mounted) {
        setState(() => _error = error.message ?? 'Could not load updates.');
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load updates.');
    }
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _load(),
      ref.read(parentPortalProvider.notifier).refresh(),
    ]);
  }

  Future<void> _openUpdate(PersistentNotification item) async {
    if (item.unread) {
      try {
        await ApiClient.instance.dio
            .post<dynamic>(StudentNotificationsRepositoryPaths.read(item.id));
      } catch (_) {
        if (mounted) setState(() => _readError = 'Read status did not sync. Retry when connected.');
      }
      unawaited(_load());
    }
    final route = parentNoticeRoute(item.destination);
    if (mounted && route != null) context.push(route);
  }

  Future<void> _openChildNotice(ParentNotification notice) async {
    if (notice.unread) {
      try {
        await ApiClient.instance.dio.post<dynamic>(
            '/api/portal-notifications/read',
            data: {
              'ids': [notice.id]
            });
        unawaited(ref.read(parentPortalProvider.notifier).refresh());
      } catch (_) {
        if (mounted) setState(() => _readError = 'Read status did not sync. Retry when connected.');
      }
    }
    final route = parentNoticeRoute(notice.destination);
    if (mounted && route != null) context.push(route);
  }

  Future<void> _markAllRead(List<ParentNotification> childNotices) async {
    final unreadChild =
        childNotices.where((n) => n.unread).map((n) => n.id).toList();
    var readFailed = false;
    await Future.wait<void>([
      ApiClient.instance.dio
          .post<dynamic>(StudentNotificationsRepositoryPaths.readAll)
          .then((_) {}),
      if (unreadChild.isNotEmpty)
        ApiClient.instance.dio.post<dynamic>('/api/portal-notifications/read',
            data: {'ids': unreadChild}).then((_) {}),
    ]).catchError((_) { readFailed = true; return <void>[]; });
    await _refreshAll();
    if (mounted) setState(() => _readError = readFailed ? 'Some read changes did not sync. Retry mark-all when connected.' : null);
  }

  /// School updates and child alerts merged into one newest-first list.
  List<({DateTime time, Widget widget})> _entries(
    List<PersistentNotification> updates,
    List<ParentNotification> childNotices,
  ) {
    final entries = <({DateTime time, Widget widget})>[
      for (final item in updates)
        if (!_unreadOnly || item.unread)
          (
            time: notificationSortKey(item.createdAt),
            widget: _NoticeCard(
              icon: notificationCategoryIcon(item.category,
                  unread: item.unread),
              title: item.title,
              body: item.body,
              time: formatNotificationTime(item.createdAt),
              unread: item.unread,
              onTap: () => _openUpdate(item),
            ),
          ),
      for (final notice in childNotices)
        if (!_unreadOnly || notice.unread)
          (
            time: notificationSortKey(notice.time),
            widget: _NoticeCard(
              icon: notice.urgent
                  ? Icons.priority_high
                  : Icons.child_care_outlined,
              title: notice.title,
              body: notice.message,
              time: formatNotificationTime(notice.time),
              unread: notice.unread,
              urgent: notice.urgent,
              onTap: () => _openChildNotice(notice),
            ),
          ),
    ]..sort((a, b) => b.time.compareTo(a.time));
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    final portalState = ref.watch(parentPortalProvider);
    final childNotices =
        portalState.portal?.notifications ?? const <ParentNotification>[];
    final updates = _updates;
    final hasUnread = (updates?.any((item) => item.unread) ?? false) ||
        childNotices.any((item) => item.unread);

    return Scaffold(
      drawer: ParentNavigation.drawer(context),
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          // Only offered while something is unread.
          if (hasUnread)
            IconButton(
              tooltip: 'Mark all read',
              onPressed: () => _markAllRead(childNotices),
              icon: const Icon(Icons.done_all),
            ),
        ],
      ),
      bottomNavigationBar: const ParentNavigationBar(selectedIndex: 0),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _refreshAll,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(TmsSpace.md),
            children: [
              NotificationFilterChips(
                unreadOnly: _unreadOnly,
                unreadCount: (updates?.where((i) => i.unread).length ?? 0) +
                    childNotices.where((i) => i.unread).length,
                onChanged: (value) => setState(() => _unreadOnly = value),
              ),
              const SizedBox(height: TmsSpace.sm),
              if (_readError != null) Padding(
                padding: const EdgeInsets.only(bottom: TmsSpace.sm), child: Text(_readError!),
              ),
              if (_error != null && updates != null) Padding(
                padding: const EdgeInsets.only(bottom: TmsSpace.sm), child: Text(_error!),
              ),
              if (_error != null && updates == null)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.cloud_off_outlined),
                    title: const Text('Could not load school updates'),
                    subtitle: Text(_error!),
                    trailing: IconButton(
                      tooltip: 'Retry',
                      onPressed: _load,
                      icon: const Icon(Icons.refresh),
                    ),
                  ),
                ),
              if ((updates == null && _error == null) ||
                  (portalState.isLoading && portalState.portal == null))
                const Padding(
                  padding: EdgeInsets.all(TmsSpace.md),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ..._entries(updates ?? const <PersistentNotification>[],
                      childNotices)
                  .map((entry) => entry.widget),
              if (_entries(updates ?? const <PersistentNotification>[],
                      childNotices)
                  .isEmpty &&
                  updates != null)
                Card(
                  child: ListTile(
                    leading: Icon(_unreadOnly
                        ? Icons.mark_email_read_outlined
                        : Icons.notifications_none),
                    title: Text(_unreadOnly
                        ? 'All caught up'
                        : 'No notifications yet'),
                    subtitle: Text(_unreadOnly
                        ? 'No unread notifications.'
                        : 'School updates and alerts about your child appear here.'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    required this.icon,
    required this.title,
    required this.body,
    required this.time,
    required this.unread,
    required this.onTap,
    this.urgent = false,
  });

  final IconData icon;
  final String title;
  final String body;
  final String time;
  final bool unread;
  final bool urgent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: unread ? 'Unread notification' : null,
      child: Card(
        color: unread ? scheme.primaryContainer : null,
        child: ListTile(
          leading: Icon(icon, color: urgent ? scheme.error : null),
          title: Text(
            title,
            style: unread ? const TextStyle(fontWeight: FontWeight.w600) : null,
          ),
          subtitle: Text(body.isEmpty ? time : '$body\n$time'),
          isThreeLine: body.isNotEmpty,
          onTap: onTap,
        ),
      ),
    );
  }
}
