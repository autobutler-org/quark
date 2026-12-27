import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  group('RemoteAccessDiagnosticsPanel', () {
    /// The remote access diagnostics panel (#3613): its lines, its buttons and
    /// their states, at a narrow and a wide viewport.
    const sampleLines = [
      RemoteAccessDiagnostic(
        id: 'turned_on',
        label: 'Turned on',
        value: 'Yes, by an admin',
        tone: RemoteAccessDiagnosticTone.good,
      ),
      RemoteAccessDiagnostic(
        id: 'connected',
        label: 'Connected',
        value: "No — it couldn't sign in to remote access, and keeps trying",
        tone: RemoteAccessDiagnosticTone.problem,
      ),
      RemoteAccessDiagnostic(
        id: 'set_up',
        label: 'Set up',
        value: 'Not finished',
        tone: RemoteAccessDiagnosticTone.warning,
      ),
      RemoteAccessDiagnostic(
        id: 'last_contact',
        label: 'Last connected',
        value: 'Today at 9:41',
      ),
    ];

    testBothViewports('shows every line without overflowing', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: RemoteAccessDiagnosticsPanel(
            diagnostics: sampleLines,
            onTestConnection: () {},
            onCopyReport: () {},
          ),
        ),
        size: size,
      );
      for (final line in sampleLines) {
        expect(
          find.byKey(ValueKey('remote_access_diagnostic_${line.id}')),
          findsOneWidget,
        );
        expect(find.text(line.label), findsOneWidget);
        expect(find.text(line.value), findsOneWidget);
      }
      expect(
        find.byKey(const ValueKey('remote_access_diagnostics_test')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('remote_access_diagnostics_copy')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports('shows a loader with no lines yet', (tester, size) async {
      await pumpAt(
        tester,
        const RemoteAccessDiagnosticsPanel(diagnostics: [], isLoading: true),
        size: size,
      );
      expect(find.byType(QuarkLoader), findsOneWidget);
    });

    testWidgets('keeps the lines on screen while reloading', (tester) async {
      await pumpAt(
        tester,
        const RemoteAccessDiagnosticsPanel(
          diagnostics: sampleLines,
          isLoading: true,
        ),
      );
      expect(find.byType(QuarkLoader), findsNothing);
      expect(find.text('Turned on'), findsOneWidget);
    });

    testWidgets('shows the error it is given', (tester) async {
      await pumpAt(
        tester,
        const RemoteAccessDiagnosticsPanel(
          diagnostics: [],
          error: "Couldn't load remote access details.",
        ),
      );
      expect(
        find.byKey(const ValueKey('remote_access_diagnostics_error')),
        findsOneWidget,
      );
      expect(find.text("Couldn't load remote access details."), findsOneWidget);
    });

    testWidgets('hides the buttons without callbacks', (tester) async {
      await pumpAt(
        tester,
        const RemoteAccessDiagnosticsPanel(diagnostics: sampleLines),
      );
      expect(
        find.byKey(const ValueKey('remote_access_diagnostics_test')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote_access_diagnostics_copy')),
        findsNothing,
      );
    });

    testWidgets('calls back from both buttons', (tester) async {
      var tested = 0;
      var copied = 0;
      await pumpAt(
        tester,
        RemoteAccessDiagnosticsPanel(
          diagnostics: sampleLines,
          onTestConnection: () => tested++,
          onCopyReport: () => copied++,
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('remote_access_diagnostics_test')),
      );
      await tester.tap(
        find.byKey(const ValueKey('remote_access_diagnostics_copy')),
      );
      expect(tested, 1);
      expect(copied, 1);
    });

    testWidgets('disables the test button while testing', (tester) async {
      var tested = 0;
      await pumpAt(
        tester,
        RemoteAccessDiagnosticsPanel(
          diagnostics: sampleLines,
          isTesting: true,
          onTestConnection: () => tested++,
        ),
      );
      expect(find.text('Testing…'), findsOneWidget);
      expect(find.byType(QuarkLoader), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('remote_access_diagnostics_test')),
      );
      expect(tested, 0);
    });

    testWidgets('disables copy with the reason it cannot', (tester) async {
      var copied = 0;
      await pumpAt(
        tester,
        RemoteAccessDiagnosticsPanel(
          diagnostics: sampleLines,
          onCopyReport: () => copied++,
          copyUnavailableReason: "This browser can't copy here.",
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('remote_access_diagnostics_copy')),
      );
      expect(copied, 0);
      expect(find.byTooltip("This browser can't copy here."), findsOneWidget);
    });
  });

  group('RemoteAccessMeasurePanel', () {
    /// The connection check panel (#4469): its network choices, its buttons and
    /// their states, and its readings, at a narrow and a wide viewport.
    const sampleNetworks = [
      RemoteAccessMeasureNetwork(id: 'home_wifi', label: 'Home Wi-Fi'),
      RemoteAccessMeasureNetwork(id: 'other_wifi', label: 'Other Wi-Fi'),
      RemoteAccessMeasureNetwork(id: 'mobile_data', label: 'Mobile data'),
      RemoteAccessMeasureNetwork(id: 'hotspot', label: 'Phone hotspot'),
    ];

    const sampleReadings = [
      RemoteAccessMeasureReading(
        id: 'home_wifi',
        network: 'Home Wi-Fi',
        headline: 'On your home network',
        measured: '2026-12-24 09:41',
        details: [
          'Answers quickly (4 ms).',
          'About 310 Mbps. Fast: good for everything, video included.',
        ],
        tone: RemoteAccessDiagnosticTone.good,
      ),
      RemoteAccessMeasureReading(
        id: 'mobile_data',
        network: 'Mobile data',
        headline: 'Through a helper server',
        measured: '2026-12-24 12:05',
        details: [
          'Answers a little slowly (96 ms).',
          'About 6 Mbps. Fine for photos and music.',
          "This device couldn't reach your Quark directly on this network, so "
              'everything takes a detour.',
        ],
        tone: RemoteAccessDiagnosticTone.warning,
      ),
    ];

    Widget buildPanel({
      List<RemoteAccessMeasureReading> readings = sampleReadings,
      String selected = 'mobile_data',
      ValueChanged<String>? onNetworkSelected,
      VoidCallback? onMeasure,
      bool isMeasuring = false,
      String? progress,
      String? error,
      VoidCallback? onCopyReport,
      String? copyUnavailableReason,
    }) => SingleChildScrollView(
      child: RemoteAccessMeasurePanel(
        networks: sampleNetworks,
        selectedNetworkId: selected,
        onNetworkSelected: onNetworkSelected ?? (_) {},
        readings: readings,
        onMeasure: onMeasure ?? () {},
        isMeasuring: isMeasuring,
        progress: progress,
        error: error,
        onCopyReport: onCopyReport,
        copyUnavailableReason: copyUnavailableReason,
      ),
    );

    testBothViewports('shows every network and reading without overflowing', (
      tester,
      size,
    ) async {
      await pumpAt(tester, buildPanel(onCopyReport: () {}), size: size);
      for (final network in sampleNetworks) {
        expect(
          find.byKey(ValueKey('remote_access_measure_network_${network.id}')),
          findsOneWidget,
        );
      }
      for (final reading in sampleReadings) {
        expect(
          find.byKey(ValueKey('remote_access_measure_reading_${reading.id}')),
          findsOneWidget,
        );
        expect(find.text(reading.headline), findsOneWidget);
        expect(find.text(reading.measured), findsOneWidget);
        for (final detail in reading.details) {
          expect(find.text(detail), findsOneWidget);
        }
      }
      expect(
        find.byKey(const ValueKey('remote_access_measure_empty')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports('says what a check costs before the first reading', (
      tester,
      size,
    ) async {
      await pumpAt(tester, buildPanel(readings: const []), size: size);
      expect(
        find.byKey(const ValueKey('remote_access_measure_empty')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports('shows progress and an error without overflowing', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        buildPanel(
          isMeasuring: true,
          progress: 'Timing a download…',
          error: "Couldn't check the connection. Try again in a moment.",
        ),
        size: size,
      );
      expect(find.text('Timing a download…'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote_access_measure_error')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('marks the chosen network and reports another choice', (
      tester,
    ) async {
      final chosen = <String>[];
      await pumpAt(tester, buildPanel(onNetworkSelected: chosen.add));
      ChoiceChip chip(String id) => tester.widget<ChoiceChip>(
        find.byKey(ValueKey('remote_access_measure_network_$id')),
      );
      expect(chip('mobile_data').selected, isTrue);
      expect(chip('hotspot').selected, isFalse);

      await tester.tap(
        find.byKey(const ValueKey('remote_access_measure_network_hotspot')),
      );
      expect(chosen, ['hotspot']);
    });

    testWidgets('runs a check from the button', (tester) async {
      var runs = 0;
      await pumpAt(tester, buildPanel(onMeasure: () => runs++));
      expect(find.text('Check this connection'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('remote_access_measure_run')));
      expect(runs, 1);
    });

    testWidgets('a running check locks the button and the choices', (
      tester,
    ) async {
      var runs = 0;
      final chosen = <String>[];
      await pumpAt(
        tester,
        buildPanel(
          isMeasuring: true,
          onMeasure: () => runs++,
          onNetworkSelected: chosen.add,
        ),
      );
      expect(find.text('Checking…'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('remote_access_measure_run')));
      await tester.tap(
        find.byKey(const ValueKey('remote_access_measure_network_hotspot')),
      );
      expect(runs, 0);
      expect(chosen, isEmpty);
      // No progress line without words for it.
      expect(
        find.byKey(const ValueKey('remote_access_measure_progress')),
        findsNothing,
      );
    });

    testWidgets('hides progress once the check is over', (tester) async {
      await pumpAt(tester, buildPanel(progress: 'Timing a download…'));
      expect(find.text('Timing a download…'), findsNothing);
    });

    testWidgets('offers Copy results only with a callback and a reading', (
      tester,
    ) async {
      await pumpAt(tester, buildPanel());
      final copy = find.byKey(const ValueKey('remote_access_measure_copy'));
      expect(copy, findsNothing);

      var copies = 0;
      await pumpAt(tester, buildPanel(onCopyReport: () => copies++));
      await tester.tap(copy);
      expect(copies, 1);

      await pumpAt(
        tester,
        buildPanel(readings: const [], onCopyReport: () => copies++),
      );
      await tester.tap(copy);
      expect(copies, 1);
    });

    testWidgets('a reason copying is impossible disables Copy results', (
      tester,
    ) async {
      var copies = 0;
      await pumpAt(
        tester,
        buildPanel(
          onCopyReport: () => copies++,
          copyUnavailableReason: "This browser can't copy here.",
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('remote_access_measure_copy')),
      );
      expect(copies, 0);
      expect(find.byTooltip("This browser can't copy here."), findsOneWidget);
    });
  });
}
