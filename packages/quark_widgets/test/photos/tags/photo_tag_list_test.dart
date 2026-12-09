import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/pump.dart';

const _tags = [
  PhotoTagItem(id: '1', name: 'beach', count: 24),
  PhotoTagItem(id: '2', name: 'birthday', count: 1),
];

void main() {
  Future<void> pumpList(
    WidgetTester tester, {
    List<PhotoTagItem> tags = _tags,
    bool isLoading = false,
    String? error,
    Size size = wideViewport,
    List<String>? events,
  }) {
    return pumpAt(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: PhotoTagList(
          tags: tags,
          isLoading: isLoading,
          error: error,
          onRename: (tag) => events?.add('rename:${tag.id}'),
          onRemove: (tag) => events?.add('remove:${tag.id}'),
        ),
      ),
      size: size,
    );
  }

  testBothViewports('lists each tag with its count', (tester, size) async {
    await pumpList(tester, size: size);

    expect(tester.takeException(), isNull);
    expect(find.text('beach'), findsOneWidget);
    expect(find.text('24 photos'), findsOneWidget);
    expect(find.text('1 photo'), findsOneWidget);
  });

  testWidgets('renames and removes through the callbacks', (tester) async {
    final events = <String>[];
    await pumpList(tester, events: events);

    await tester.tap(find.byKey(const ValueKey('photo_tag_rename_1')));
    await tester.tap(find.byKey(const ValueKey('photo_tag_remove_2')));
    expect(events, ['rename:1', 'remove:2']);
  });

  testWidgets('offers no buttons on another account\'s tag', (tester) async {
    await pumpList(
      tester,
      tags: const [PhotoTagItem(id: '9', name: 'sunset', ownerName: 'sam')],
    );

    expect(find.byKey(const ValueKey('photo_tag_row_9')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_tag_rename_9')), findsNothing);
    expect(find.byKey(const ValueKey('photo_tag_remove_9')), findsNothing);
  });

  testWidgets('shows a loader, the empty state, and the error', (tester) async {
    await pumpList(tester, tags: const [], isLoading: true);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpList(tester, tags: const []);
    expect(find.byKey(const ValueKey('photo_tag_list_empty')), findsOneWidget);

    await pumpList(tester, error: "Couldn't load your tags.");
    final errorFinder = find.byKey(const ValueKey('photo_tag_list_error'));
    expect(errorFinder, findsOneWidget);
    expect(find.text('beach'), findsNothing);
    final errorContext = tester.element(errorFinder);
    final errorText = tester.widget<Text>(errorFinder);
    expect(errorText.style?.color, QuarkTokens.of(errorContext).error);
  });
}
