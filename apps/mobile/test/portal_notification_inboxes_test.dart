// Phone-size checks for the three notification inboxes.
//
// Lochan's test log (30 Nov) asked for one date-sorted list, Facebook-style,
// instead of the old "account updates" / "student alerts" sections, with the
// student portal's unread filter on the teacher and parent portals too. These
// tests render the real screens in a 360 px phone viewport and check that:
//   * every portal shows a single newest-first list,
//   * the legacy section headings are gone,
//   * the All / Unread chips filter the list,
//   * "Mark all read" reaches the server endpoint,
//   * nothing overflows at phone width.
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tms_mobile/core/network/api_client.dart';
import 'package:tms_mobile/core/providers/feature_flags_provider.dart';
import 'package:tms_mobile/features/parent/data/parent_portal_repository.dart';
import 'package:tms_mobile/features/parent/models/parent_portal.dart';
import 'package:tms_mobile/features/parent/screens/parent_notifications_screen.dart';
import 'package:tms_mobile/features/parent/viewmodels/parent_portal_viewmodel.dart';
import 'package:tms_mobile/features/student/screens/student_notifications_screen.dart';
import 'package:tms_mobile/features/teacher/screens/teacher_notifications_screen.dart';

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object? data, int status) => ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      },
    );

/// Three notices published out of order: the newest is unread, the middle one
/// is unread, the oldest is already read.
Map<String, dynamic> _inboxPayload() => {
      'notifications': [
        {
          'id': 'notif-old',
          'category': 'ATTENDANCE',
          'title': 'Attendance marked',
          'body': 'Marked IN at Baneshwor.',
          'destination': 'attendance',
          'entityId': null,
          'readAt': '2026-12-01T06:00:00.000Z',
          'createdAt': '2026-12-01T06:00:00.000Z',
        },
        {
          'id': 'notif-new',
          'category': 'CALENDAR',
          'title': 'Exam schedule published',
          'body': 'See the academic calendar.',
          'destination': 'calendar',
          'entityId': null,
          'readAt': null,
          'createdAt': '2026-12-10T06:00:00.000Z',
        },
        {
          'id': 'notif-mid',
          'category': 'LEAVE',
          'title': 'Leave request approved',
          'body': 'Your request has been approved.',
          'destination': 'leave',
          'entityId': null,
          'readAt': null,
          'createdAt': '2026-12-05T06:00:00.000Z',
        },
      ],
      'page': 1,
      'pageSize': 50,
      'total': 3,
      'unreadCount': 2,
    };

/// Wires the singleton Dio (used directly by the teacher and parent inboxes)
/// to canned responses and records the read-state calls it receives.
Dio _stubDio({List<String>? calls}) {
  return ApiClient.buildDio(
    baseUrl: 'https://test.invalid',
    adapter: _StubAdapter((options) async {
      final path = options.path;
      calls?.add('${options.method} $path');
      if (path == '/api/notifications' && options.method == 'GET') {
        return _json(_inboxPayload(), 200);
      }
      if (path == '/api/notifications/read-all' && options.method == 'POST') {
        return _json({'ok': true}, 200);
      }
      if (path.startsWith('/api/notifications/') && path.endsWith('/read')) {
        return _json({'ok': true}, 200);
      }
      if (path == '/api/portal-notifications/read') {
        return _json({'ok': true}, 200);
      }
      return _json({'message': 'not stubbed: $path'}, 404);
    }),
  );
}

Future<void> _pumpPhone(
  WidgetTester tester,
  Widget screen, {
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = const Size(360, 780);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(home: screen),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.text(text)).dy;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ApiClient.instance.setDioForTesting(_stubDio());
  });

  tearDown(ApiClient.instance.resetForTesting);

  testWidgets('teacher inbox is one newest-first list with the unread filter',
      (tester) async {
    final calls = <String>[];
    ApiClient.instance.setDioForTesting(_stubDio(calls: calls));

    await _pumpPhone(tester, const TeacherNotificationsScreen());

    expect(tester.takeException(), isNull);
    expect(find.text('Exam schedule published'), findsOneWidget);
    expect(find.text('Leave request approved'), findsOneWidget);
    expect(find.text('Attendance marked'), findsOneWidget);

    // Newest first, regardless of the order the server returned them in.
    expect(_top(tester, 'Exam schedule published'),
        lessThan(_top(tester, 'Leave request approved')));
    expect(_top(tester, 'Leave request approved'),
        lessThan(_top(tester, 'Attendance marked')));

    // The old split sections are gone.
    expect(find.text('Account updates'), findsNothing);
    expect(find.text('Student alerts'), findsNothing);
    expect(find.text('Current student alerts'), findsNothing);

    // Unread filter hides the already-read notice.
    await tester.tap(find.text('Unread (2)'));
    await tester.pumpAndSettle();
    expect(find.text('Attendance marked'), findsNothing);
    expect(find.text('Exam schedule published'), findsOneWidget);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Attendance marked'), findsOneWidget);

    await tester.tap(find.text('Mark all read'));
    await tester.pumpAndSettle();
    expect(calls, contains('POST /api/notifications/read-all'));
  });

  testWidgets('parent inbox merges school updates and child alerts by date',
      (tester) async {
    await _pumpPhone(
      tester,
      const ParentNotificationsScreen(),
      overrides: [
        parentPortalRepositoryProvider
            .overrideWith((ref) => _FakeParentPortalRepository()),
        parentPortalProvider.overrideWith(
          (ref) => ParentPortalViewModel(
            repository: _FakeParentPortalRepository(),
          ),
        ),
        featureFlagsProvider.overrideWith(
          (ref) => FeatureFlagsNotifier('PARENT'),
        ),
      ],
    );

    expect(tester.takeException(), isNull);
    // One list: the server inbox and the child alert sit together, newest
    // first (child alert 8 Dec between the 10 Dec and 5 Dec updates).
    expect(find.text('Exam schedule published'), findsOneWidget);
    expect(find.text('Left school early'), findsOneWidget);
    expect(find.text('Leave request approved'), findsOneWidget);
    expect(_top(tester, 'Exam schedule published'),
        lessThan(_top(tester, 'Left school early')));
    expect(_top(tester, 'Left school early'),
        lessThan(_top(tester, 'Leave request approved')));

    expect(find.text('Account updates'), findsNothing);
    expect(find.text('Student alerts'), findsNothing);
  });

  testWidgets('student inbox is one newest-first list at phone width',
      (tester) async {
    await _pumpPhone(tester, const StudentNotificationsScreen());

    expect(tester.takeException(), isNull);
    expect(find.text('Exam schedule published'), findsOneWidget);
    expect(find.text('Leave request approved'), findsOneWidget);
    expect(_top(tester, 'Exam schedule published'),
        lessThan(_top(tester, 'Leave request approved')));

    expect(find.text('Account updates'), findsNothing);
    expect(find.text('Current student alerts'), findsNothing);

    await tester.tap(find.text('Unread (2)'));
    await tester.pumpAndSettle();
    expect(find.text('Attendance marked'), findsNothing);
    expect(find.text('Exam schedule published'), findsOneWidget);
  });
}

class _FakeParentPortalRepository extends ParentPortalRepository {
  _FakeParentPortalRepository() : super(dio: Dio());

  @override
  Future<ParentPortal> fetchPortal({
    String? studentId,
    CancelToken? cancelToken,
  }) async =>
      ParentPortal.fromJson(_portalJson());
}

Map<String, dynamic> _portalJson() => {
      'bookingWindowHours': 36,
      'children': [
        {
          'id': 'student-1',
          'name': 'API Child One',
          'initials': 'AO',
          'grade': 'Grade 8',
          'branch': 'Baneshwor',
          'rollNumber': 'ABC123',
          'blocked': false,
          'attendanceRate': 80,
          'outstanding': 0,
        },
      ],
      'selected': {
        'id': 'student-1',
        'name': 'API Child One',
        'initials': 'AO',
        'grade': 'Grade 8',
        'branch': 'Baneshwor',
        'rollNumber': 'ABC123',
        'blocked': false,
        'attendanceRate': 80,
        'outstanding': 0,
      },
      'sessions': const [],
      'attendance': const [],
      'invoices': const [],
      'remarks': const [],
      'leaves': const [],
      'events': const [],
      'notifications': [
        {
          'id': 'child-1',
          'title': 'Left school early',
          'message': 'Your child left after the second period.',
          'time': '2026-12-08T06:00:00.000Z',
          'destination': 'attendance',
          'urgent': false,
          'unread': true,
        },
      ],
      'teachers': const [],
      'messages': const [],
    };
