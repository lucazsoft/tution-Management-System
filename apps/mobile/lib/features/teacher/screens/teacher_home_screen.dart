/// API-backed teacher home screen (MVVM).
///
/// Reads [TeacherPortalViewModel] (one `GET /api/teacher/workspace` per
/// load). Covers loading / empty / error / denied / offline states; the
/// offline banner shows when connectivity drops but cached data exists.
library;

import 'package:tms_mobile/shared/widgets/badge_count.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:nepali_utils/nepali_utils.dart';
import 'package:tms_mobile/core/sync/sync.dart';
import 'package:tms_mobile/core/notifications/inbox_unread_provider.dart';

import 'package:tms_mobile/core/theme/app_colors.dart';
import 'package:tms_mobile/features/teacher/models/teacher_models.dart';
import 'package:tms_mobile/features/teacher/models/teacher_portal_dto.dart';
import 'package:tms_mobile/features/teacher/data/teacher_portal_repository.dart';
import 'package:tms_mobile/features/teacher/screens/geo_attendance_screen.dart';
import 'package:tms_mobile/features/teacher/screens/teacher_class_detail_screen.dart';
import 'package:tms_mobile/features/teacher/viewmodels/teacher_portal_viewmodel.dart';
import 'package:tms_mobile/features/teacher/widgets/teacher_record_states.dart';
import 'package:tms_mobile/features/teacher/widgets/teacher_navigation.dart';
import 'package:tms_mobile/features/student/widgets/nepal_date_time.dart';
import 'package:tms_mobile/shared/widgets/today_timetable_tile.dart';

class TeacherHomeScreen extends ConsumerStatefulWidget {
  const TeacherHomeScreen({super.key, this.initialTab = 0});

  final int initialTab;

  @override
  ConsumerState<TeacherHomeScreen> createState() => _TeacherHomeScreenState();
}

class _TeacherHomeScreenState extends ConsumerState<TeacherHomeScreen> {
  late int _tab;
  List<TeacherAcademicEvent>? _events;
  String? _eventsError;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab;
    _loadEvents();
  }

  Future<void> _loadEvents() async {
    try {
      final events = await TeacherPortalRepository().fetchCalendar();
      if (mounted) {
        setState(() {
          _events = events;
          _eventsError = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _eventsError = 'Could not load events.');
    }
  }

  @override
  void didUpdateWidget(covariant TeacherHomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) _tab = widget.initialTab;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(teacherPortalViewModelProvider);
    final vm = ref.read(teacherPortalViewModelProvider.notifier);
    final connectivity = ref.watch(connectivityMonitorProvider);
    final offline = connectivity == ConnectivityState.offline;
    final showAppBarActions = MediaQuery.sizeOf(context).width >= 360;

    return Scaffold(
      drawer: TeacherNavigation.drawer(context),
      appBar: AppBar(
        title: Text(
          _tab == 1 ? 'Attendance' : 'Teacher Home',
          style:
              GoogleFonts.fraunces(fontWeight: FontWeight.w700, fontSize: 22),
        ),
        actions: showAppBarActions
            ? [
                IconButton(
                  icon: const Icon(Icons.calendar_month_outlined),
                  tooltip: 'Timetable',
                  onPressed: () => context.push('/teacher/timetable'),
                ),
                Consumer(builder: (context, ref, _) {
                  final unread =
                      ref.watch(inboxUnreadCountProvider).valueOrNull ?? 0;
                  return Semantics(
                    label: '$unread unread notifications',
                    button: true,
                    child: Badge(
                      isLabelVisible: unread > 0,
                      label: Text(badgeCountLabel(unread)),
                      child: IconButton(
                        icon: const Icon(Icons.notifications_outlined),
                        tooltip: 'Notifications',
                        onPressed: () async {
                          await context.push('/teacher/notifications');
                          // Re-read the count so it matches what was just read.
                          ref.invalidate(inboxUnreadCountProvider);
                        },
                      ),
                    ),
                  );
                }),
              ]
            : null,
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (offline && state.hasData) const TeacherOfflineBar(),
            Expanded(child: _body(context, state, vm, offline)),
          ],
        ),
      ),
      bottomNavigationBar: TeacherDashboardNavigationBar(
        selectedIndex: _tab < 2 ? _tab : _tab + 1,
        onDestinationSelected: (i) {
          if (i == 2) {
            context.go('/teacher/messages');
          } else if (i == 3) {
            // Classes opens today's timetable directly (same as the drawer).
            context.go('/teacher/timetable');
          } else {
            // Home, Attendance and More are tabs of this screen.
            setState(() => _tab = i < 2 ? i : i - 1);
          }
        },
      ),
    );
  }

  Widget _body(
    BuildContext context,
    TeacherPortalState state,
    TeacherPortalViewModel vm,
    bool offline,
  ) {
    if (state.isLoading && !state.hasData) {
      return const TeacherLoadingView(message: 'Loading your classes...');
    }
    if (state.isDenied && !state.hasData) {
      return TeacherDeniedView(message: state.error);
    }
    if (state.isOffline && !state.hasData) {
      return TeacherOfflineView(onRetry: vm.load);
    }
    if (state.hasError && !state.hasData) {
      return TeacherErrorView(
        message: state.error ?? 'Could not load the teacher workspace.',
        onRetry: vm.load,
      );
    }
    final workspace = state.workspace;
    if (workspace == null ||
        workspace.todayClasses.isEmpty && workspace.classes.isEmpty) {
      if (workspace != null &&
          workspace.todayClasses.isEmpty &&
          workspace.classes.isEmpty) {
        return const TeacherEmptyView(
          icon: Icons.event_available_rounded,
          title: 'No classes assigned',
          message: 'You have no classes today or this week.',
        );
      }
      return TeacherEmptyView(
        icon: Icons.event_available_rounded,
        title: 'No data',
        message: state.error ?? 'Nothing to show right now.',
      );
    }
    switch (_tab) {
      case 1:
        return _AttendanceTab(
          workspace: workspace,
          onMarkAttendance: (today) => _openGeo(context, workspace, today),
        );
      case 2:
        return _ClassesTab(workspace: workspace);
      case 3:
        return _MoreTab(workspace: workspace);
      case 0:
      default:
        return RefreshIndicator(
          onRefresh: () async {
            await Future.wait([vm.refresh(), _loadEvents()]);
          },
          child: _TodayTab(
            workspace: workspace,
            events: _events,
            eventsError: _eventsError,
            onRetryEvents: _loadEvents,
            onClockAttendance: () => _openGeoForWorkspace(context, workspace),
            onAttendClass: (today) => _openGeo(context, workspace, today),
            onOpenAttendance: () => setState(() => _tab = 1),
            onUpdateSyllabus: () => context.push('/teacher/syllabus'),
            onAssignHomework: () => context.push('/teacher/homework'),
            onEnterResults: () => context.push('/teacher/results'),
            onOpenDailyUpdates: () => context.push('/teacher/daily-updates'),
          ),
        );
    }
  }

  Future<void> _openGeo(
    BuildContext context,
    TeacherWorkspace workspace,
    TeacherTodayClass today,
  ) async {
    final match = workspace.classes.where((c) => c.id == today.classId);
    final branch = match.isEmpty ? null : match.first.branch;
    final now = DateTime.now();
    final session = TeacherClassSession(
      id: today.sessionId,
      subject: '${today.courseName} - ${today.className}',
      room: today.scheduleLabel ?? '',
      branch: today.branchName ?? branch?.name ?? '',
      enrolledCount: match.isEmpty ? 0 : match.first.studentCount,
      status: ClassSessionStatus.scheduled,
      scheduledStart: now,
      scheduledEnd: now,
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => GeoAttendanceScreen(
          session: session,
          branchId: branch?.id,
          branchRadiusMeters: branch?.radiusMeters,
          branchLatitude: branch?.latitude,
          branchLongitude: branch?.longitude,
        ),
      ),
    );
    if (mounted) {
      await ref.read(teacherPortalViewModelProvider.notifier).refresh();
    }
  }

  Future<void> _openGeoForWorkspace(
    BuildContext context,
    TeacherWorkspace workspace,
  ) async {
    final today =
        workspace.todayClasses.isEmpty ? null : workspace.todayClasses.first;
    TeacherClassInfo? klass;
    if (today != null) {
      for (final item in workspace.classes) {
        if (item.id == today.classId) {
          klass = item;
          break;
        }
      }
    }
    klass ??= workspace.classes.isEmpty ? null : workspace.classes.first;
    final branch = klass?.branch ??
        (workspace.branches.isEmpty ? null : workspace.branches.first);
    if (branch == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No branch is assigned for attendance.')),
      );
      return;
    }
    final now = DateTime.now();
    final session = TeacherClassSession(
      id: today?.sessionId ?? 'teacher-clock-${branch.id}',
      subject: today == null
          ? 'Teacher attendance'
          : '${today.courseName} - ${today.className}',
      room: today?.scheduleLabel ?? klass?.scheduleLabel ?? '',
      branch: branch.name,
      enrolledCount: klass?.studentCount ?? 0,
      status: ClassSessionStatus.scheduled,
      scheduledStart: now,
      scheduledEnd: now,
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => GeoAttendanceScreen(
          session: session,
          branchId: branch.id,
          branchRadiusMeters: branch.radiusMeters,
          branchLatitude: branch.latitude,
          branchLongitude: branch.longitude,
        ),
      ),
    );
    if (mounted) {
      await ref.read(teacherPortalViewModelProvider.notifier).refresh();
    }
  }
}

class _TodayTab extends StatelessWidget {
  const _TodayTab({
    required this.workspace,
    required this.events,
    required this.eventsError,
    required this.onRetryEvents,
    required this.onClockAttendance,
    required this.onAttendClass,
    required this.onOpenAttendance,
    required this.onUpdateSyllabus,
    required this.onAssignHomework,
    required this.onEnterResults,
    this.onOpenDailyUpdates,
  });

  final TeacherWorkspace workspace;
  final List<TeacherAcademicEvent>? events;
  final String? eventsError;
  final VoidCallback onRetryEvents;
  final VoidCallback onClockAttendance;
  final ValueChanged<TeacherTodayClass> onAttendClass;
  final VoidCallback onOpenAttendance;
  final VoidCallback onUpdateSyllabus;
  final VoidCallback onAssignHomework;
  final VoidCallback onEnterResults;
  final VoidCallback? onOpenDailyUpdates;

  @override
  Widget build(BuildContext context) {
    final items = workspace.todayClasses;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        _ClockCard(workspace: workspace, onPressed: onClockAttendance),
        const SizedBox(height: 16),
        _PendingDailyUpdatesAlertCard(
          pendingCount: workspace.pendingUpdateCount,
          onTap: onOpenDailyUpdates ?? () => context.push('/teacher/daily-updates'),
        ),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
              child: Text('Today\'s timetable',
                  style: Theme.of(context).textTheme.titleLarge)),
          TextButton(
              onPressed: () => context.push('/teacher/timetable'),
              child: const Text('Full timetable'))
        ]),
        const SizedBox(height: 4),
        if (items.isEmpty)
          const TeacherEmptyView(
            icon: Icons.event_available_rounded,
            title: 'No classes today',
            message: 'Enjoy the day - nothing scheduled.',
          )
        else
          _TodayTimetableTable(
            items: items,
            onAttendClass: onAttendClass,
          ),
        const SizedBox(height: 24),
        Text(
          'Quick actions',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        _QuickActions(
          onAttendance: onOpenAttendance,
          onSyllabus: onUpdateSyllabus,
          onHomework: onAssignHomework,
          onResults: onEnterResults,
        ),
        const SizedBox(height: 24),
        _TeacherUpcomingEvents(
          events: events,
          error: eventsError,
          onRetry: onRetryEvents,
        ),
      ],
    );
  }
}

class _TodayTimetableTable extends StatelessWidget {
  const _TodayTimetableTable({
    required this.items,
    required this.onAttendClass,
  });

  final List<TeacherTodayClass> items;
  final ValueChanged<TeacherTodayClass> onAttendClass;

  String get _todayKey => const [
        'Mon',
        'Tue',
        'Wed',
        'Thu',
        'Fri',
        'Sat',
        'Sun'
      ][DateTime.now().weekday - 1];

  List<({TeacherTodayClass item, TeacherScheduleSlot? slot})> get _rows {
    final rows = <({TeacherTodayClass item, TeacherScheduleSlot? slot})>[];
    for (final item in items) {
      final todaySlots = item.slots
          .where((slot) => slot.matchesDay(_todayKey))
          .toList()
        ..sort((a, b) => a.start.compareTo(b.start));
      if (todaySlots.isEmpty) {
        rows.add((item: item, slot: null));
      } else {
        rows.addAll(todaySlots.map((slot) => (item: item, slot: slot)));
      }
    }
    rows.sort((a, b) =>
        (a.slot?.start ?? '99:99').compareTo(b.slot?.start ?? '99:99'));
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(children: [
          for (final row in rows)
            TodayTimetableTile(
              startTime: row.slot?.start.isNotEmpty == true
                  ? row.slot!.start
                  : 'Today',
              endTime: row.slot?.end ?? '',
              subject: row.item.courseName,
              details:
                  '${row.item.className} · ${row.slot?.room?.trim().isNotEmpty == true ? row.slot!.room : row.item.branchName ?? 'Room not assigned'}',
              onTap: () => onAttendClass(row.item),
            ),
        ]),
      ),
    );
  }
}

String _nepalTime(DateTime value) {
  final nepal = value.toUtc().add(const Duration(minutes: 345));
  return '${_two(nepal.hour)}:${_two(nepal.minute)} Nepal time';
}

String _two(int value) => value.toString().padLeft(2, '0');

class _AttendanceTab extends ConsumerStatefulWidget {
  const _AttendanceTab(
      {required this.workspace, required this.onMarkAttendance});

  final TeacherWorkspace workspace;
  final void Function(TeacherTodayClass) onMarkAttendance;

  @override
  ConsumerState<_AttendanceTab> createState() => _AttendanceTabState();
}

class _AttendanceTabState extends ConsumerState<_AttendanceTab> {
  String? _classId;
  Map<String, String> _statuses = {};

  @override
  void initState() {
    super.initState();
    _selectClass(widget.workspace.classes.firstOrNull);
  }

  @override
  void didUpdateWidget(covariant _AttendanceTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final selected = _selectedClass;
    if (selected == null) {
      _selectClass(widget.workspace.classes.firstOrNull);
    } else if (!identical(oldWidget.workspace, widget.workspace)) {
      _selectClass(selected);
    }
  }

  TeacherClassInfo? get _selectedClass {
    for (final item in widget.workspace.classes) {
      if (item.id == _classId) return item;
    }
    return null;
  }

  void _selectClass(TeacherClassInfo? selected) {
    _classId = selected?.id;
    _statuses = selected == null
        ? {}
        : {
            for (final student in selected.students)
              student.id: _editableStatusForStudent(selected, student),
          };
  }

  String _editableStatusForStudent(
    TeacherClassInfo selected,
    TeacherStudent student,
  ) {
    final saved = _savedStatusForStudent(selected, student.id);
    if (saved == 'PRESENT' && !student.isFeeBlocked) return 'PRESENT';
    return 'ABSENT';
  }

  String? _savedStatusForStudent(TeacherClassInfo selected, String studentId) {
    final today = _dateOnly(DateTime.now());
    for (final record in selected.attendance.reversed) {
      if (record.studentId != studentId) continue;
      final recordDate = record.date;
      if (recordDate == null || _dateOnly(recordDate) == today) {
        return record.status;
      }
    }
    return null;
  }

  Future<void> _save() async {
    final selected = _selectedClass;
    if (selected == null || _statuses.isEmpty) return;
    if (!widget.workspace.checkedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Clock in before taking class attendance.'),
        ),
      );
      return;
    }
    final saved = await ref
        .read(teacherPortalViewModelProvider.notifier)
        .saveClassAttendance(classId: selected.id, records: _statuses);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(saved
            ? 'Class attendance saved.'
            : 'Could not save class attendance. Please try again.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final workspace = widget.workspace;
    final stamps = workspace.stamps;
    final selected = _selectedClass;
    final saving =
        ref.watch(teacherPortalViewModelProvider).savingClassAttendance;
    final present =
        _statuses.values.where((value) => value == 'PRESENT').length;
    final absent = _statuses.values.where((value) => value == 'ABSENT').length;
    final excused = selected == null
        ? 0
        : selected.students
            .where((student) =>
                _savedStatusForStudent(selected, student.id) == 'EXCUSED')
            .length;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Today\'s stamps', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (stamps.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'No stamps yet. Mark your attendance from a class below.',
            ),
          )
        else
          for (final stamp in stamps.take(10))
            ListTile(
              leading: const Icon(Icons.fingerprint),
              title: Text(stamp.stampType),
              subtitle: Text(
                '${stamp.branchName ?? ''}${stamp.timestamp == null ? '' : ' - ${stamp.timestamp!.toLocal()}'}',
              ),
            ),
        const SizedBox(height: 16),
        if (workspace.todayClasses.isEmpty)
          const TeacherEmptyView(
            icon: Icons.event_available_rounded,
            title: 'No classes today',
            message: 'Nothing to mark attendance for.',
          )
        else
          _TodayTimetableTable(
            items: workspace.todayClasses,
            onAttendClass: widget.onMarkAttendance,
          ),
        const SizedBox(height: 24),
        Text('Class attendance',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          workspace.checkedIn
              ? 'Mark today\'s roster and save when it is ready.'
              : 'Clock in first to unlock class attendance.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        if (workspace.classes.isEmpty)
          const TeacherEmptyView(
            icon: Icons.groups_outlined,
            title: 'No assigned class',
            message: 'Class attendance appears after a class is assigned.',
          )
        else ...[
          DropdownButtonFormField<String>(
            key: ValueKey(_classId),
            initialValue: _classId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Class',
              border: OutlineInputBorder(),
            ),
            items: [
              for (final item in workspace.classes)
                DropdownMenuItem(value: item.id, child: Text(item.name)),
            ],
            onChanged: (value) {
              final next = workspace.classes
                  .where((item) => item.id == value)
                  .firstOrNull;
              setState(() => _selectClass(next));
            },
          ),
          if (selected != null) ...[
            const SizedBox(height: 12),
            if (selected.students.isEmpty)
              const TeacherEmptyView(
                icon: Icons.group_off_outlined,
                title: 'No students enrolled',
                message: 'Enroll students before recording attendance.',
              )
            else
              for (final student in selected.students)
                _StudentAttendanceRow(
                  student: student,
                  value: _statuses[student.id] ?? 'ABSENT',
                  savedStatus: _savedStatusForStudent(selected, student.id),
                  onChanged: (value) => setState(
                    () => _statuses = {..._statuses, student.id: value},
                  ),
                ),
            const SizedBox(height: 12),
            _ClassAttendanceSummary(
              total: selected.students.length,
              present: present,
              absent: absent,
              excused: excused,
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed:
                    saving || selected.students.isEmpty || !workspace.checkedIn
                        ? null
                        : _save,
                icon: saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(saving ? 'Saving attendance' : 'Save attendance'),
              ),
            ),
          ],
        ],
      ],
    );
  }
}

String _dateOnly(DateTime value) {
  final local = value.toLocal();
  final month = local.month.toString().padLeft(2, '0');
  final day = local.day.toString().padLeft(2, '0');
  return '${local.year}-$month-$day';
}

class _ClassAttendanceSummary extends StatelessWidget {
  const _ClassAttendanceSummary({
    required this.total,
    required this.present,
    required this.absent,
    required this.excused,
  });

  final int total;
  final int present;
  final int absent;
  final int excused;

  @override
  Widget build(BuildContext context) {
    final counts = [
      _AttendanceCount(label: 'Students', value: '$total'),
      _AttendanceCount(label: 'Present', value: '$present'),
      _AttendanceCount(label: 'Absent', value: '$absent'),
      _AttendanceCount(label: 'Excused', value: '$excused'),
    ];
    return Card(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth < 340 ? 2 : 4;
          final width = constraints.maxWidth / columns;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Wrap(
              runSpacing: 12,
              children: [
                for (final count in counts)
                  SizedBox(
                    width: width,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: count,
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AttendanceCount extends StatelessWidget {
  const _AttendanceCount({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        Text(
          value,
          style: Theme.of(context)
              .textTheme
              .titleMedium
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
      ],
    );
  }
}

class _StudentAttendanceRow extends StatelessWidget {
  const _StudentAttendanceRow({
    required this.student,
    required this.value,
    required this.savedStatus,
    required this.onChanged,
  });

  final TeacherStudent student;
  final String value;
  final String? savedStatus;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final initials = student.name
        .split(' ')
        .where((part) => part.isNotEmpty)
        .map((part) => part[0])
        .take(2)
        .join();
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Row(
          children: [
            CircleAvatar(child: Text(initials.isEmpty ? '?' : initials)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(student.name,
                      style: Theme.of(context).textTheme.titleSmall),
                  Text(
                    savedStatus == 'EXCUSED'
                        ? 'Excused leave recorded'
                        : student.isFeeBlocked
                            ? 'Fee-blocked: Present unavailable'
                            : savedStatus == null
                                ? 'Active enrollment'
                                : 'Saved as ${savedStatus!.toLowerCase()}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(
                  value: 'PRESENT',
                  label: const Text('P'),
                  enabled: !student.isFeeBlocked && savedStatus != 'EXCUSED',
                ),
                ButtonSegment(
                  value: 'ABSENT',
                  label: const Text('A'),
                  enabled: savedStatus != 'EXCUSED',
                ),
              ],
              selected: {value},
              showSelectedIcon: false,
              onSelectionChanged: (next) {
                final status = next.first;
                if (savedStatus == 'EXCUSED') return;
                if (student.isFeeBlocked && status == 'PRESENT') return;
                onChanged(status);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ClassesTab extends StatelessWidget {
  const _ClassesTab({required this.workspace});

  final TeacherWorkspace workspace;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Assigned classes',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (workspace.classes.isEmpty)
          const TeacherEmptyView(
            icon: Icons.school_outlined,
            title: 'No classes assigned',
            message: 'Your assigned classes will appear here.',
          )
        else
          for (final item in workspace.classes)
            Card(
              child: ListTile(
                leading: const Icon(Icons.school_outlined),
                title: Text(item.name),
                subtitle: Text(
                  [
                    item.subject,
                    if (item.branch != null) item.branch!.name,
                    '${item.studentCount} students',
                    if (item.scheduleLabel != null) item.scheduleLabel!,
                  ].join(' - '),
                ),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => TeacherClassDetailScreen(klass: item),
                  ),
                ),
              ),
            ),
        const SizedBox(height: 16),
        FilledButton.tonalIcon(
          onPressed: () => context.push('/teacher/timetable'),
          icon: const Icon(Icons.calendar_month_outlined),
          label: const Text('Open full timetable'),
        ),
      ],
    );
  }
}

class _ClockCard extends StatefulWidget {
  const _ClockCard({required this.workspace, required this.onPressed});

  final TeacherWorkspace workspace;
  final VoidCallback onPressed;

  @override
  State<_ClockCard> createState() => _ClockCardState();
}

class _TeacherUpcomingEvents extends StatelessWidget {
  const _TeacherUpcomingEvents({
    required this.events,
    required this.error,
    required this.onRetry,
  });

  final List<TeacherAcademicEvent>? events;
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final upcoming = (events ?? const <TeacherAcademicEvent>[]).where((event) {
      final end = (event.endDate ?? event.startDate).toLocal();
      return !DateTime(end.year, end.month, end.day).isBefore(today);
    }).toList()
      ..sort((a, b) => a.startDate.compareTo(b.startDate));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Upcoming events',
                  style: Theme.of(context).textTheme.titleLarge),
            ),
            TextButton(
              onPressed: () => context.push('/teacher/calendar'),
              child: const Text('View calendar'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (events == null && error == null)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            ),
          )
        else if (error != null && events == null)
          Card(
            child: ListTile(
              leading: const Icon(Icons.event_busy_outlined),
              title: const Text('Events unavailable'),
              subtitle: Text(error!),
              trailing: IconButton(
                  onPressed: onRetry, icon: const Icon(Icons.refresh)),
            ),
          )
        else if (upcoming.isEmpty)
          const Card(
            child: ListTile(
              leading: Icon(Icons.event_available_outlined),
              title: Text('No upcoming events'),
              subtitle: Text(
                'New calendar events will appear here when they are published.',
              ),
            ),
          )
        else
          for (final event in upcoming.take(3))
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                onTap: () => context.push('/teacher/calendar'),
                leading: CircleAvatar(
                  backgroundColor: kColorPrimary.withValues(alpha: .1),
                  foregroundColor: kColorPrimary,
                  child: Text('${event.startDate.toNepaliDateTime().day}'),
                ),
                title: Text(event.title),
                subtitle: Text([
                  _eventDate(event),
                  if (event.type.isNotEmpty) event.type,
                  if (event.description.isNotEmpty) event.description,
                ].join(' · ')),
                trailing: const Icon(Icons.chevron_right_rounded),
              ),
            ),
      ],
    );
  }

  String _eventDate(TeacherAcademicEvent event) {
    final start = nepaliDateLabel(event.startDate);
    final end = event.endDate;
    if (end == null || _sameDay(event.startDate, end)) return start;
    return '$start – ${nepaliDateLabel(end)}';
  }

  bool _sameDay(DateTime a, DateTime b) {
    final first = a.toLocal();
    final second = b.toLocal();
    return first.year == second.year &&
        first.month == second.month &&
        first.day == second.day;
  }
}

class _ClockCardState extends State<_ClockCard> {
  late DateTime _now;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lastStamp = widget.workspace.lastStampAt == null
        ? 'No attendance stamp yet'
        : 'Last ${widget.workspace.lastStampType ?? 'stamp'} at ${_nepalTime(widget.workspace.lastStampAt!)}';
    return Semantics(
      liveRegion: true,
      label:
          '${widget.workspace.checkedIn ? 'Clocked in' : 'Not clocked in'}. ${nepaliDateLabel(_now)}. ${nepalClockLabel(_now)} Nepal time. $lastStamp',
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF082F5B), Color(0xFF1769B0)],
          ),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF0B3969).withValues(alpha: .22),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Stack(
          children: [
            const Positioned(
              right: -24,
              top: -34,
              child: Icon(Icons.circle, size: 142, color: Color(0x14FFFFFF)),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final icon = Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .14),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          widget.workspace.checkedIn
                              ? Icons.how_to_reg_rounded
                              : Icons.schedule_rounded,
                          color: widget.workspace.checkedIn
                              ? const Color(0xFF7EE2A8)
                              : Colors.white,
                          size: 26,
                        ),
                      );
                      final dateTime = Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .12),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0x30FFFFFF)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              nepaliDateLabel(_now),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${nepalClockLabel(_now)} · Nepal time',
                              style: const TextStyle(
                                  color: Colors.white70, fontSize: 11),
                            ),
                          ],
                        ),
                      );

                      if (constraints.maxWidth < 360) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Align(alignment: Alignment.centerLeft, child: icon),
                            const SizedBox(height: 12),
                            Align(
                              alignment: Alignment.centerRight,
                              child: dateTime,
                            ),
                          ],
                        );
                      }

                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          icon,
                          const Spacer(),
                          dateTime,
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                  Text(
                    widget.workspace.checkedIn
                        ? 'Clocked in'
                        : 'Clock in for today',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: Colors.white,
                          height: 1.2,
                        ),
                  ),
                  const SizedBox(height: 4),
                  Text(lastStamp,
                      style: const TextStyle(color: Colors.white70)),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: kColorPrimary,
                      ),
                      onPressed: widget.onPressed,
                      icon: Icon(widget.workspace.checkedIn
                          ? Icons.logout_rounded
                          : Icons.login_rounded),
                      label: Text(widget.workspace.checkedIn
                          ? 'Open clock out'
                          : 'Clock in with location'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickActions extends StatelessWidget {
  const _QuickActions({
    required this.onAttendance,
    required this.onSyllabus,
    required this.onHomework,
    required this.onResults,
  });

  final VoidCallback onAttendance;
  final VoidCallback onSyllabus;
  final VoidCallback onHomework;
  final VoidCallback onResults;

  @override
  Widget build(BuildContext context) {
    final actions = [
      _QuickActionTile(
        icon: Icons.how_to_reg_outlined,
        label: 'Attendance',
        onTap: onAttendance,
      ),
      _QuickActionTile(
        icon: Icons.menu_book_outlined,
        label: 'Update syllabus',
        onTap: onSyllabus,
      ),
      _QuickActionTile(
        icon: Icons.assignment_outlined,
        label: 'Homework',
        onTap: onHomework,
      ),
      _QuickActionTile(
        icon: Icons.analytics_outlined,
        label: 'Enter results',
        onTap: onResults,
      ),
    ];
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: actions.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        mainAxisExtent: 44,
      ),
      itemBuilder: (context, index) => actions[index],
    );
  }
}

class _QuickActionTile extends StatelessWidget {
  const _QuickActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 20),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(44),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

class _MoreTab extends StatelessWidget {
  const _MoreTab({required this.workspace});

  final TeacherWorkspace workspace;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        ListTile(
          leading: const Icon(Icons.person),
          title: Text(workspace.teacherName),
          subtitle: Text(workspace.designation),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.business_outlined),
          title: const Text('Branches'),
          subtitle: Text(
            workspace.branches.isEmpty
                ? 'None assigned'
                : workspace.branches.map((b) => b.name).join(', '),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.class_outlined),
          title: const Text('Assigned classes'),
          subtitle: Text('${workspace.classes.length}'),
        ),
        ListTile(
          leading: const Icon(Icons.event_note_outlined),
          title: const Text('Leave requests'),
          subtitle: Text('${workspace.leaves.length}'),
          onTap: () => context.push('/teacher/leave'),
        ),
        ListTile(
          leading: const Icon(Icons.calendar_month_outlined),
          title: const Text('Academic calendar'),
          subtitle: const Text('Events, examinations, and deadlines'),
          onTap: () => context.push('/teacher/calendar'),
        ),
        ListTile(
          leading: const Icon(Icons.menu_book_outlined),
          title: const Text('Syllabus tracker'),
          subtitle: const Text('Plan chapters, topics, and progress'),
          onTap: () => context.push('/teacher/syllabus'),
        ),
        ListTile(
          leading: const Icon(Icons.assignment_outlined),
          title: const Text('Homework'),
          subtitle: const Text('Assign and review recent homework'),
          onTap: () => context.push('/teacher/homework'),
        ),
        ListTile(
          leading: const Icon(Icons.analytics_outlined),
          title: const Text('Results'),
          subtitle: const Text('Enter marks and publish paper evidence'),
          onTap: () => context.push('/teacher/results'),
        ),
        ListTile(
          leading: const Icon(Icons.edit_note_rounded),
          title: const Text('Daily updates'),
          subtitle: Text(
            workspace.pendingUpdateCount > 0
                ? '${workspace.pendingUpdateCount} pending classroom notes'
                : 'All daily updates submitted',
          ),
          onTap: () => context.push('/teacher/daily-updates'),
        ),
        ListTile(
          leading: const Icon(Icons.receipt_long_outlined),
          title: const Text('Salary slips'),
          subtitle: Text(
            workspace.payrolls.isEmpty
                ? 'Pay history appears after the first salary calculation'
                : 'Latest: ${workspace.payrolls.first.statusLabel}',
          ),
          onTap: () => context.push('/teacher/salary-slips'),
        ),
      ],
    );
  }
}

class _PendingDailyUpdatesAlertCard extends StatelessWidget {
  const _PendingDailyUpdatesAlertCard({
    required this.pendingCount,
    required this.onTap,
  });

  final int pendingCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isPending = pendingCount > 0;
    final backgroundColor =
        isPending ? const Color(0xFFFFF7ED) : const Color(0xFFF0FDF4);
    final borderColor =
        isPending ? const Color(0xFFFED7AA) : const Color(0xFFBBF7D0);
    final iconColor =
        isPending ? const Color(0xFFEA580C) : const Color(0xFF16A34A);
    final titleColor =
        isPending ? const Color(0xFF9A3412) : const Color(0xFF166534);
    final subtitleColor =
        isPending ? const Color(0xFFB45309) : const Color(0xFF15803D);

    return Card(
      color: backgroundColor,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderColor, width: 1.2),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: isPending
                      ? const Color(0xFFFFEDD5)
                      : const Color(0xFFDCFCE7),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isPending
                      ? Icons.notification_important_rounded
                      : Icons.task_alt_rounded,
                  color: iconColor,
                  size: 24,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            isPending
                                ? '$pendingCount ${pendingCount == 1 ? 'Daily Update Pending' : 'Daily Updates Pending'}'
                                : 'Daily Updates',
                            style: GoogleFonts.roboto(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: titleColor,
                            ),
                          ),
                        ),
                        if (isPending) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEA580C),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$pendingCount',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      isPending
                          ? 'Classroom progress notes required · Tap to record'
                          : '0 updates pending · All classroom notes recorded',
                      style: GoogleFonts.roboto(
                        fontSize: 12.5,
                        color: subtitleColor,
                      ),
                    ),
                  ],
                ),
              ),
              if (isPending) ...[
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: onTap,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFEA580C),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    minimumSize: const Size(0, 36),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Update',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(width: 4),
                      Icon(Icons.arrow_forward_rounded, size: 14),
                    ],
                  ),
                ),
              ] else ...[
                const SizedBox(width: 8),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 15,
                  color: iconColor.withValues(alpha: 0.8),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
