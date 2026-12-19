// The settings list you drill into: a list on a phone, a sidebar when wide.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _groups = [
  SettingsHubGroup(
    title: 'For you',
    items: [
      SettingsHubItem(
        id: 'general',
        icon: Icons.tune,
        title: 'General',
        description: 'Theme, this device and your apps',
      ),
      SettingsHubItem(
        id: 'account',
        icon: Icons.person_outline,
        title: 'Account',
        description: 'Password, recovery phrase and sign-in',
      ),
    ],
  ),
  SettingsHubGroup(
    title: 'This Quark',
    note: 'Changes here apply to the whole household.',
    items: [
      SettingsHubItem(
        id: 'health',
        icon: Icons.monitor_heart_outlined,
        title: 'Health',
        description: 'How the Quark is doing right now',
      ),
    ],
  ),
  SettingsHubGroup(title: 'Empty', items: []),
];

Widget _hub({
  String? selectedId,
  ValueChanged<String>? onSelect,
  VoidCallback? onBack,
  Widget? header,
}) => QuarkSettingsHub(
  title: 'Settings',
  groups: _groups,
  selectedId: selectedId,
  onSelect: onSelect ?? (_) {},
  onBack: onBack ?? () {},
  header: header,
  contentBuilder: (context, id) => Text('content of $id'),
);

void main() {
  testBothViewports('with nothing open, a phone shows the list alone and a '
      'wide window opens the first section beside it', (tester, size) async {
    await pumpAt(tester, _hub(), size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('settings_hub_row_general')), findsOne);
    expect(find.byKey(const ValueKey('settings_hub_row_health')), findsOne);
    expect(find.byKey(const ValueKey('settings_hub_back')), findsNothing);
    if (size == narrowViewport) {
      expect(find.textContaining('content of'), findsNothing);
      expect(find.text('Theme, this device and your apps'), findsOne);
      expect(find.text('Changes here apply to the whole household.'), findsOne);
    } else {
      expect(find.text('content of general'), findsOne);
      expect(find.text('Theme, this device and your apps'), findsNothing);
      expect(
        tester.getRect(find.text('content of general')).left,
        greaterThan(
          tester
              .getRect(find.byKey(const ValueKey('settings_hub_row_general')))
              .right,
        ),
      );
    }
  });

  testBothViewports('an open section fills a phone under a back strip, and '
      'sits beside the list on a wide window', (tester, size) async {
    await pumpAt(tester, _hub(selectedId: 'account'), size: size);

    expect(tester.takeException(), isNull);
    expect(find.text('content of account'), findsOne);
    expect(
      find.byKey(const ValueKey('settings_hub_content_account')),
      findsOne,
    );
    if (size == narrowViewport) {
      expect(find.byKey(const ValueKey('settings_hub_back')), findsOne);
      expect(find.byTooltip('Back to Settings'), findsOne);
      expect(
        find.byKey(const ValueKey('settings_hub_row_general')),
        findsNothing,
      );
    } else {
      expect(find.byKey(const ValueKey('settings_hub_back')), findsNothing);
      final row = tester.widget<ListTile>(
        find.byKey(const ValueKey('settings_hub_row_account')),
      );
      expect(row.selected, isTrue);
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('settings_hub_row_general')),
            )
            .selected,
        isFalse,
      );
    }
  });

  testLargeText('the list survives large text', (tester, size) async {
    await pumpAt(tester, _hub(), size: size);
    expect(tester.takeException(), isNull);
  });

  testLargeText('an open section survives large text', (tester, size) async {
    await pumpAt(tester, _hub(selectedId: 'health'), size: size);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a group with no sections is left out', (tester) async {
    await pumpAt(tester, _hub(), size: narrowViewport);
    expect(find.text('Empty'), findsNothing);
    expect(find.text('This Quark'), findsOne);
  });

  testWidgets('the header sits above the first group of the list', (
    tester,
  ) async {
    await pumpAt(
      tester,
      _hub(header: const Text('Not connected')),
      size: narrowViewport,
    );
    expect(
      tester.getRect(find.text('Not connected')).bottom,
      lessThanOrEqualTo(tester.getRect(find.text('For you')).top),
    );
  });

  testWidgets('an unknown id falls back to the list on a phone', (
    tester,
  ) async {
    await pumpAt(tester, _hub(selectedId: 'gone'), size: narrowViewport);
    expect(find.byKey(const ValueKey('settings_hub_row_general')), findsOne);
    expect(find.textContaining('content of'), findsNothing);
  });

  testWidgets('tapping a row reports its id', (tester) async {
    final picked = <String>[];
    await pumpAt(tester, _hub(onSelect: picked.add), size: narrowViewport);
    await tester.tap(find.byKey(const ValueKey('settings_hub_row_health')));
    expect(picked, ['health']);
  });

  testWidgets('tapping a sidebar row reports its id', (tester) async {
    final picked = <String>[];
    await pumpAt(tester, _hub(selectedId: 'general', onSelect: picked.add));
    await tester.tap(find.byKey(const ValueKey('settings_hub_row_account')));
    expect(picked, ['account']);
  });

  testWidgets('the back button reports back', (tester) async {
    var backs = 0;
    await pumpAt(
      tester,
      _hub(selectedId: 'account', onBack: () => backs++),
      size: narrowViewport,
    );
    await tester.tap(find.byKey(const ValueKey('settings_hub_back')));
    expect(backs, 1);
  });
}
