import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _tags = [
  PhotoTagItem(id: '1', name: 'Taxes', count: 4),
  PhotoTagItem(id: '2', name: 'Receipts', count: 1),
  PhotoTagItem(id: '3', name: 'EmptyTag', count: 0),
];

void main() {
  Future<void> pumpPicker(
    WidgetTester tester, {
    List<PhotoTagItem> tags = _tags,
    Set<String> selected = const {},
    bool isLoading = false,
    String? error,
    bool manage = true,
    Size size = wideViewport,
    List<String>? events,
  }) {
    return pumpAt(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: FileTagFilterPicker(
          tags: tags,
          selectedTagIds: selected,
          isLoading: isLoading,
          error: error,
          onTagToggled: (tag, on) => events?.add('tag:${tag.id}:$on'),
          onManageTags: manage ? () => events?.add('manage') : null,
        ),
      ),
      size: size,
    );
  }

  bool chipSelected(WidgetTester tester, String key) =>
      tester.widget<FilterChip>(find.byKey(ValueKey(key))).selected;

  testBothViewports('shows every own tag as a chip without overflow', (
    tester,
    size,
  ) async {
    await pumpPicker(tester, size: size, selected: {'2'});

    expect(tester.takeException(), isNull);
    expect(chipSelected(tester, 'file_tag_filter_picker_tag_1'), isFalse);
    expect(chipSelected(tester, 'file_tag_filter_picker_tag_2'), isTrue);
    expect(find.text('Taxes (4)'), findsOneWidget);
    expect(find.text('Receipts (1)'), findsOneWidget);
    expect(find.text('EmptyTag'), findsOneWidget);
  });

  testWidgets('reports each chip tapped and the manage button', (tester) async {
    final events = <String>[];
    await pumpPicker(tester, selected: {'2'}, events: events);

    await tester.tap(
      find.byKey(const ValueKey('file_tag_filter_picker_tag_1')),
    );
    await tester.tap(
      find.byKey(const ValueKey('file_tag_filter_picker_tag_2')),
    );
    await tester.tap(
      find.byKey(const ValueKey('file_tag_filter_picker_manage')),
    );
    expect(events, ['tag:1:true', 'tag:2:false', 'manage']);
  });

  testWidgets("leaves out another account's tags and a missing manage", (
    tester,
  ) async {
    await pumpPicker(
      tester,
      manage: false,
      tags: const [
        PhotoTagItem(id: '1', name: 'Taxes', count: 2),
        PhotoTagItem(id: '9', name: 'Private', ownerName: 'sam'),
      ],
    );

    expect(
      find.byKey(const ValueKey('file_tag_filter_picker_tag_1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('file_tag_filter_picker_tag_9')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('file_tag_filter_picker_manage')),
      findsNothing,
    );
  });

  testWidgets('shows a loader, the empty state, and the error', (tester) async {
    await pumpPicker(tester, tags: const [], isLoading: true);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpPicker(tester, tags: const []);
    expect(
      find.byKey(const ValueKey('file_tag_filter_picker_empty')),
      findsOneWidget,
    );

    await pumpPicker(tester, error: "Couldn't load your tags.");
    final errorFinder = find.byKey(
      const ValueKey('file_tag_filter_picker_error'),
    );
    expect(errorFinder, findsOneWidget);
    expect(find.text('Taxes (4)'), findsNothing);
    final errorText = tester.widget<Text>(errorFinder);
    expect(
      errorText.style?.color,
      QuarkTokens.of(tester.element(errorFinder)).error,
    );
  });
}
