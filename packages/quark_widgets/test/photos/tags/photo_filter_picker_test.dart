import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/pump.dart';

const _tags = [
  PhotoTagItem(id: '1', name: 'beach', count: 24),
  PhotoTagItem(id: '2', name: 'birthday', count: 1),
];

void main() {
  Future<void> pumpPicker(
    WidgetTester tester, {
    List<PhotoTagItem> tags = _tags,
    bool favorites = false,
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
        child: PhotoFilterPicker(
          favorites: favorites,
          tags: tags,
          selectedTagIds: selected,
          isLoading: isLoading,
          error: error,
          onFavoritesChanged: (on) => events?.add('favorites:$on'),
          onTagToggled: (tag, on) => events?.add('tag:${tag.id}:$on'),
          onManageTags: manage ? () => events?.add('manage') : null,
        ),
      ),
      size: size,
    );
  }

  bool chipSelected(WidgetTester tester, String key) =>
      tester.widget<FilterChip>(find.byKey(ValueKey(key))).selected;

  testBothViewports('shows favorites and every tag as a chip', (
    tester,
    size,
  ) async {
    await pumpPicker(tester, size: size, favorites: true, selected: {'2'});

    expect(tester.takeException(), isNull);
    expect(chipSelected(tester, 'photo_filter_picker_favorites'), isTrue);
    expect(chipSelected(tester, 'photo_filter_picker_tag_1'), isFalse);
    expect(chipSelected(tester, 'photo_filter_picker_tag_2'), isTrue);
    expect(find.text('beach'), findsOneWidget);
  });

  testWidgets('reports each chip tapped and the manage button', (tester) async {
    final events = <String>[];
    await pumpPicker(tester, selected: {'2'}, events: events);

    await tester.tap(
      find.byKey(const ValueKey('photo_filter_picker_favorites')),
    );
    await tester.tap(find.byKey(const ValueKey('photo_filter_picker_tag_1')));
    await tester.tap(find.byKey(const ValueKey('photo_filter_picker_tag_2')));
    await tester.tap(find.byKey(const ValueKey('photo_filter_picker_manage')));
    expect(events, ['favorites:true', 'tag:1:true', 'tag:2:false', 'manage']);
  });

  testWidgets('leaves out another account\'s tags and a missing manage', (
    tester,
  ) async {
    await pumpPicker(
      tester,
      manage: false,
      tags: const [
        PhotoTagItem(id: '1', name: 'beach'),
        PhotoTagItem(id: '9', name: 'sunset', ownerName: 'sam'),
      ],
    );

    expect(find.byKey(const ValueKey('photo_filter_picker_tag_1')), findsOne);
    expect(
      find.byKey(const ValueKey('photo_filter_picker_tag_9')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('photo_filter_picker_manage')),
      findsNothing,
    );
  });

  testWidgets('shows a loader, the empty state, and the error', (tester) async {
    await pumpPicker(tester, tags: const [], isLoading: true);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpPicker(tester, tags: const []);
    expect(
      find.byKey(const ValueKey('photo_filter_picker_empty')),
      findsOneWidget,
    );

    await pumpPicker(tester, error: "Couldn't load your tags.");
    final errorFinder = find.byKey(const ValueKey('photo_filter_picker_error'));
    expect(errorFinder, findsOneWidget);
    expect(find.text('beach'), findsNothing);
    // Favorites still filters when the tags could not be listed.
    expect(
      find.byKey(const ValueKey('photo_filter_picker_favorites')),
      findsOneWidget,
    );
    final errorText = tester.widget<Text>(errorFinder);
    expect(
      errorText.style?.color,
      QuarkTokens.of(tester.element(errorFinder)).error,
    );
  });
}
