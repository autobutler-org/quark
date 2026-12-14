import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/widgets/system/people_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/text_scale.dart';

/// System's People tab (#4152), which was the Users page: the requests, the
/// accounts, the groups (#1910) and the recent decisions on requests (#2730),
/// in one list.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      final Object? body = switch (request.url.path) {
        '/api/v0/admin/users' => [
          {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
        ],
        '/api/v0/auth/status' => {'setup': true, 'accessRequestsEnabled': true},
        '/api/v0/admin/groups' => [
          {'id': 1, 'name': 'everyone', 'builtin': true, 'members': []},
          {
            'id': 2,
            'name': 'Family',
            'builtin': false,
            'members': [
              {'id': 1, 'username': 'ada'},
            ],
          },
        ],
        '/api/v0/admin/account-requests/history' => [
          {
            'username': 'eli',
            'outcome': 'denied',
            'decidedBy': 'ada',
            'decidedAt': DateTime.now().toUtc().toIso8601String(),
          },
        ],
        _ => null,
      };
      return body == null
          ? http.Response('', 404)
          : http.Response(jsonEncode(body), 200);
    });
  });

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  for (final (name, size) in [
    // Tall, so the whole list is built and its order can be read.
    ('narrow', const Size(360, 4000)),
    ('wide', const Size(1280, 4000)),
  ]) {
    testWidgets('lists requests, people, groups, then decisions ($name)', (
      tester,
    ) async {
      setViewport(tester, size);

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();

      double top(Finder finder) => tester.getTopLeft(finder).dy;
      final headings = [
        for (final title in ['Requests', 'People', 'Groups']) find.text(title),
        find.text('Recent decisions'),
      ];
      final rows = [
        find.byKey(const ValueKey('user_row_ada')),
        find.byKey(const ValueKey('group_row_1')),
        find.byKey(const ValueKey('group_row_2')),
        find.byKey(const ValueKey('decision_row_0')),
      ];
      for (final finder in [...headings, ...rows]) {
        expect(finder, findsOneWidget);
      }
      for (var i = 1; i < headings.length; i++) {
        expect(top(headings[i]), greaterThan(top(headings[i - 1])));
      }
      expect(top(rows[0]), greaterThan(top(headings[1])));
      expect(top(rows[1]), greaterThan(top(headings[2])));
      expect(find.text('Every account'), findsOneWidget);
      expect(find.text('1 member'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Disposing the tab stops its refresh timer.
      await tester.pumpWidget(const SizedBox());
    });
  }

  // #2730: who was let in or turned away, by whom and when.
  testWidgets('lists the recent decisions under the accounts', (tester) async {
    setViewport(tester, const Size(1280, 2400));

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: const Scaffold(body: PeopleTab()),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('decision_row_0'));
    await tester.ensureVisible(row);
    expect(find.text('Recent decisions'), findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text('eli')),
      findsOneWidget,
    );
    expect(find.text('Denied by ada · just now'), findsOneWidget);
    expect(
      tester.getTopLeft(row).dy,
      greaterThan(
        tester.getTopLeft(find.byKey(const ValueKey('user_row_ada'))).dy,
      ),
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  // #2482: an approved or denied request leaves the list, so the page says
  // what happened to it. #2730: and the decision joins the recent ones
  // without waiting for the Quark's event.
  for (final (action, said, outcome, recorded) in [
    (
      'approve',
      'Approved grace. They can sign in now.',
      'approved',
      'Approved by ada · just now',
    ),
    ('deny', "Denied grace's request.", 'denied', 'Denied by ada · just now'),
  ]) {
    testWidgets('says what $action did to the request', (tester) async {
      var decided = false;
      sharedHttpClientFactory = () => MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/v0/admin/$action/grace') {
          decided = true;
          return http.Response('{}', 200);
        }
        final Object? body = switch (path) {
          '/api/v0/admin/users' => [
            {'id': 1, 'username': 'ada', 'isAdmin': true, 'status': 'active'},
            if (!decided)
              {
                'id': 2,
                'username': 'grace',
                'isAdmin': false,
                'status': 'pending',
              },
          ],
          '/api/v0/auth/status' => {
            'setup': true,
            'accessRequestsEnabled': true,
          },
          '/api/v0/admin/groups' => <Object>[],
          '/api/v0/admin/account-requests/history' => [
            if (decided)
              {
                'username': 'grace',
                'outcome': outcome,
                'decidedBy': 'ada',
                'decidedAt': DateTime.now().toUtc().toIso8601String(),
              },
          ],
          _ => null,
        };
        return body == null
            ? http.Response('', 404)
            : http.Response(jsonEncode(body), 200);
      });
      setViewport(tester, const Size(1280, 2400));

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: const Scaffold(body: PeopleTab()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No decisions yet'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('request_${action}_grace')));
      await tester.pumpAndSettle();

      expect(decided, isTrue);
      expect(find.byKey(const ValueKey('request_row_grace')), findsNothing);
      expect(find.text(said), findsOneWidget);
      expect(find.text('No decisions yet'), findsNothing);
      expect(find.text(recorded), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });
  }

  // #2606, #2603, #2605: the tab survives 200% text on a phone and a
  // desktop, and every control on it, top to bottom, is labeled and big
  // enough to hit.
  testLargeText('the tab lays out', (tester, _) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: const Scaffold(body: PeopleTab()),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('group_row_2')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);

    await tester.pumpWidget(const SizedBox());
  });
}
