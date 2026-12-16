import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/services/morning_summary_prefs.dart';
import 'package:quark/widgets/settings/morning_summary_section.dart';

/// The Morning summary section of Settings (#4852), over a controller whose
/// phone and Quark are fakes.
void main() {
  final enabled = find.byKey(const ValueKey('settings_morning_summary'));
  final time = find.byKey(const ValueKey('settings_morning_summary_time'));
  final note = find.byKey(const ValueKey('settings_morning_summary_note'));

  MorningSummaryController controller({required bool allowed}) {
    MorningSummarySettings stored = (enabled: false, minuteOfDay: 7 * 60 + 30);
    return MorningSummaryController(
      listEvents: (from, to) async => const [],
      loadHiddenCalendars: () async => const {},
      scheduleAlert: (alert) async {},
      cancelAlert: (id) async {},
      areAllowed: () async => allowed,
      requestPermission: () async => allowed,
      loadSettings: () async => stored,
      saveSettings: (settings) async => stored = settings,
      isSignedIn: () => true,
      use24Hour: () => false,
      isSupported: () => true,
      clock: () => DateTime(2026, 12, 16, 6),
    );
  }

  Future<void> pump(WidgetTester tester, MorningSummaryController c) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MorningSummarySection(controller: c),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('turning it on shows the time it comes', (tester) async {
    await pump(tester, controller(allowed: true));
    expect(time, findsNothing);

    await tester.tap(enabled);
    await tester.pumpAndSettle();

    expect(time, findsOneWidget);
    expect(find.text('7:30 AM'), findsOneWidget);
    expect(note, findsNothing);
  });

  testWidgets('a phone that refuses alerts says how to allow them', (
    tester,
  ) async {
    await pump(tester, controller(allowed: false));

    await tester.tap(enabled);
    await tester.pumpAndSettle();

    expect(time, findsNothing);
    expect(find.text(MorningSummarySectionState.blockedNote), findsOneWidget);
  });
}
