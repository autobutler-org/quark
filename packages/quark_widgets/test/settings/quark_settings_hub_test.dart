// The settings list you drill into: a list on a phone, a sidebar when wide,
// with count badges, a summary header, and search by setting name.
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _groups = [
  SettingsHubGroup(
    title: 'For you',
    items: [
      SettingsHubItem(
        id: 'appearance',
        icon: Icons.palette_outlined,
        title: 'Appearance',
        description: 'Dark · Classic',
        settings: ['Theme', 'High contrast', 'Left-handed mode'],
      ),
      SettingsHubItem(
        id: 'account',
        icon: Icons.person_outline,
        title: 'Account',
        description: 'Password, recovery phrase and sign-in',
        settings: ['Change password', 'Recovery phrase'],
      ),
    ],
  ),
  SettingsHubGroup(
    title: 'This Quark',
    note: 'Changes here apply to the whole household.',
    items: [
      SettingsHubItem(
        id: 'people',
        icon: Icons.group_outlined,
        title: 'People',
        description: '1 request waiting',
        badgeCount: 1,
        badgeLabel: '1 request waiting',
        settings: ['Requests', 'People', 'Groups'],
      ),
      SettingsHubItem(
        id: 'health',
        icon: Icons.monitor_heart_outlined,
        title: 'Health',
        description: '2 alerts',
        badgeCount: 2,
        badgeTone: SettingsHubBadgeTone.warning,
        settings: ['CPU', 'Memory', 'Disk'],
      ),
    ],
  ),
  SettingsHubGroup(title: 'Empty', items: []),
];

Widget _hub({
  String? selectedId,
  ValueChanged<String>? onSelect,
  VoidCallback? onBack,
  Widget? banner,
  Widget? header,
  String? searchQuery,
  ValueChanged<String>? onSearchChanged,
}) => QuarkSettingsHub(
  title: 'Settings',
  groups: _groups,
  selectedId: selectedId,
  onSelect: onSelect ?? (_) {},
  onBack: onBack ?? () {},
  banner: banner,
  header: header,
  searchQuery: searchQuery,
  onSearchChanged: onSearchChanged,
  contentBuilder: (context, id) => Text('content of $id'),
);

void main() {
  testBothViewports('with nothing open, a phone shows the list alone and a '
      'wide window opens the first section beside it', (tester, size) async {
    await pumpAt(tester, _hub(), size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('settings_hub_row_appearance')), findsOne);
    expect(find.byKey(const ValueKey('settings_hub_row_health')), findsOne);
    expect(find.byKey(const ValueKey('settings_hub_back')), findsNothing);
    // Badges show in both narrow list and wide sidebar.
    expect(find.byKey(const ValueKey('settings_hub_badge_people')), findsOne);
    expect(find.byKey(const ValueKey('settings_hub_badge_health')), findsOne);
    expect(
      find.byKey(const ValueKey('settings_hub_badge_appearance')),
      findsNothing,
    );
    if (size == narrowViewport) {
      expect(find.textContaining('content of'), findsNothing);
      expect(find.text('Dark · Classic'), findsOne);
      expect(find.text('Changes here apply to the whole household.'), findsOne);
    } else {
      expect(find.text('content of appearance'), findsOne);
      expect(find.text('Dark · Classic'), findsNothing);
      expect(
        tester.getRect(find.text('content of appearance')).left,
        greaterThan(
          tester
              .getRect(
                find.byKey(const ValueKey('settings_hub_row_appearance')),
              )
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
        find.byKey(const ValueKey('settings_hub_row_appearance')),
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
              find.byKey(const ValueKey('settings_hub_row_appearance')),
            )
            .selected,
        isFalse,
      );
    }
  });

  testBothViewports('summary header and search field lay out in both sizes', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      _hub(
        header: const QuarkSettingsSummaryCard(
          username: 'ada',
          subtitle: 'Admin · Home',
          healthLabel: 'Your Quark is working well',
          healthTone: SettingsHealthTone.good,
        ),
        searchQuery: '',
        onSearchChanged: (_) {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('settings_summary_card')), findsOne);
    expect(find.byKey(const ValueKey('settings_hub_search')), findsOne);
  });

  testBothViewports('searching by setting name finds its section', (
    tester,
    size,
  ) async {
    final picked = <String>[];
    await pumpAt(
      tester,
      _hub(
        searchQuery: 'contrast',
        onSearchChanged: (_) {},
        onSelect: picked.add,
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('High contrast'), findsOne);
    expect(find.text('Appearance'), findsOne);
    expect(find.byKey(const ValueKey('settings_hub_row_people')), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('settings_hub_search_result_appearance_0')),
    );
    expect(picked, ['appearance']);
  });

  testBothViewports('an unmatched search shows an empty state', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      _hub(searchQuery: 'unicorn', onSearchChanged: (_) {}),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('settings_hub_search_empty')), findsOne);
    expect(find.textContaining('unicorn'), findsWidgets);
  });

  testLargeText('the list survives large text', (tester, size) async {
    await pumpAt(
      tester,
      _hub(
        header: const QuarkSettingsSummaryCard(
          username: 'ada',
          subtitle: 'Admin · Home',
          healthLabel: 'Your Quark is working well',
          healthTone: SettingsHealthTone.good,
        ),
        searchQuery: '',
        onSearchChanged: (_) {},
      ),
      size: size,
    );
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

  testWidgets('banner shows on the narrow list but not in the wide sidebar', (
    tester,
  ) async {
    await pumpAt(
      tester,
      _hub(banner: const Text('Offline banner')),
      size: narrowViewport,
    );
    expect(find.text('Offline banner'), findsOne);

    await pumpAt(
      tester,
      _hub(banner: const Text('Offline banner')),
      size: wideViewport,
    );
    expect(find.text('Offline banner'), findsNothing);
  });

  testWidgets('clearing search reports an empty query', (tester) async {
    final queries = <String>[];
    await pumpAt(
      tester,
      _hub(searchQuery: 'theme', onSearchChanged: queries.add),
      size: narrowViewport,
    );

    await tester.tap(find.byKey(const ValueKey('settings_hub_search_clear')));
    expect(queries, ['']);
  });

  testWidgets('an unknown id falls back to the list on a phone', (
    tester,
  ) async {
    await pumpAt(tester, _hub(selectedId: 'gone'), size: narrowViewport);
    expect(find.byKey(const ValueKey('settings_hub_row_appearance')), findsOne);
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
    await pumpAt(tester, _hub(selectedId: 'appearance', onSelect: picked.add));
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

  testWidgets('wide aligns the settings list boundary to a vertical hinge '
      '(#6047)', (tester) async {
    const size = Size(951, 669);
    const hinge = Rect.fromLTRB(467, 0, 484, 669);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            displayFeatures: const [
              DisplayFeature(
                bounds: hinge,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: child!,
        ),
        home: Scaffold(body: _hub(selectedId: 'account')),
      ),
    );
    await tester.pump();

    final rowRect = tester.getRect(
      find.byKey(const ValueKey('settings_hub_row_account')),
    );
    final contentRect = tester.getRect(
      find.byKey(const ValueKey('settings_hub_content_account')),
    );
    expect(rowRect.right, lessThanOrEqualTo(hinge.left));
    expect(contentRect.left, greaterThanOrEqualTo(hinge.right));
    expect(tester.takeException(), isNull);
  });
}
