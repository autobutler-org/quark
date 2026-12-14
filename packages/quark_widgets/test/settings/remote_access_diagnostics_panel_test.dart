import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The remote access diagnostics panel (#3613): its lines, its buttons and
/// their states, at a narrow and a wide viewport.
const _lines = [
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

void main() {
  testBothViewports('shows every line without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: RemoteAccessDiagnosticsPanel(
          diagnostics: _lines,
          onTestConnection: () {},
          onCopyReport: () {},
        ),
      ),
      size: size,
    );
    for (final line in _lines) {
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
      const RemoteAccessDiagnosticsPanel(diagnostics: _lines, isLoading: true),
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
      const RemoteAccessDiagnosticsPanel(diagnostics: _lines),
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
        diagnostics: _lines,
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
        diagnostics: _lines,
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
        diagnostics: _lines,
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
}
