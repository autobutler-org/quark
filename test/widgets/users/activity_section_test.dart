import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/activity_controller.dart';
import 'package:quark/models/activity_event.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/users/activity_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Account activity and the Activity log as a person reads them (#5448):
/// sentences, not action names, and an error that is a sentence too.
void main() {
  Future<void> pump(
    WidgetTester tester,
    ActivityController controller, {
    bool household = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.light),
          Brightness.light,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ActivitySection(
              household: household,
              controller: controller,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('writes each event as a sentence, with its reason and age', (
    tester,
  ) async {
    final c = ActivityController(
      list: ({before}) async => before == null
          ? ActivityPage(
              events: [
                ActivityEvent(
                  id: 9,
                  occurredAt: DateTime.now().subtract(
                    const Duration(minutes: 5),
                  ),
                  action: 'account.disabled',
                  actor: 'alex',
                  target: 'mom',
                  reason: 'asked to',
                ),
              ],
              nextBefore: 9,
            )
          : ActivityPage(
              events: [
                ActivityEvent(
                  id: 2,
                  occurredAt: DateTime(2026, 1, 5),
                  action: 'auth.password_changed',
                  actor: 'mom',
                  target: 'mom',
                ),
              ],
            ),
      markSeen: (_) async {},
    );
    addTearDown(c.dispose);
    await pump(tester, c, household: true);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await c.load();
    await tester.pump();

    expect(find.text("alex turned off mom's account."), findsOneWidget);
    expect(find.text('Reason: asked to'), findsOneWidget);
    expect(find.text('5m ago'), findsOneWidget);
    expect(find.text('account.disabled'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('activity_show_older')));
    await tester.pump();
    await tester.pump();

    expect(find.text("mom's password was changed."), findsOneWidget);
    expect(find.text('Jan 5, 2026'), findsOneWidget);
    expect(find.byKey(const ValueKey('activity_show_older')), findsNothing);
  });

  testWidgets('a load that fails reads as a sentence', (tester) async {
    final c = ActivityController(
      list: ({before}) async => throw const ApiException(500),
      markSeen: (_) async {},
    );
    addTearDown(c.dispose);
    await pump(tester, c);

    await c.load();
    await tester.pump();

    expect(
      find.text(
        Errors.message(const ApiException(500), 'load your account activity'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('ApiException'), findsNothing);
  });

  testWidgets('an empty log says so in each view’s own words', (tester) async {
    final c = ActivityController(
      list: ({before}) async => const ActivityPage(events: []),
      markSeen: (_) async {},
    );
    addTearDown(c.dispose);

    await pump(tester, c);
    await c.load();
    await tester.pump();
    expect(find.text('Nothing has been done to your account'), findsOneWidget);

    await pump(tester, c, household: true);
    await tester.pump();
    expect(find.text('No activity yet'), findsOneWidget);
  });
}
