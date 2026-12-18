import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/ssh_access_controller.dart';
import 'package:quark/models/ssh_access_status.dart';
import 'package:quark/widgets/settings/ssh_access_section.dart';

import '../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #2131: turning SSH on opens a shell to the network, so it asks first.
void main() {
  final toggle = find.byKey(const ValueKey('ssh_enabled_switch'));

  Future<List<String>> pumpSection(WidgetTester tester, Size size) async {
    setViewport(tester, size);

    final calls = <String>[];
    final controller = SshAccessController(
      getStatus: () async =>
          const SshAccessStatus(available: true, enabled: false, keys: []),
      setEnabled: (on) async => calls.add('enabled $on'),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SshAccessSection(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return calls;
  }

  for (final (label, size) in [
    ('narrow', narrowViewport),
    ('wide', wideViewport),
  ]) {
    testWidgets('lays out without overflow ($label)', (tester) async {
      await pumpSection(tester, size);
      expect(toggle, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('asks before turning SSH on', (tester) async {
    final calls = await pumpSection(tester, wideViewport);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('Turn on SSH access?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(calls, ['enabled true']);
  });
}
