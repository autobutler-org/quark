import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/pump.dart';

const _mine = [
  PhotoTagItem(id: '1', name: 'beach', count: 24),
  PhotoTagItem(id: '2', name: 'birthday', count: 1),
  PhotoTagItem(id: '3', name: 'grandma', count: 57),
];

const _onPhoto = [
  PhotoTagItem(id: '1', name: 'beach'),
  PhotoTagItem(id: '12', name: 'sunset', ownerName: 'sam'),
];

void main() {
  Future<void> pumpEditor(
    WidgetTester tester, {
    List<PhotoTagItem> tags = _onPhoto,
    List<PhotoTagItem> suggestions = _mine,
    int photoCount = 1,
    String? error,
    Size size = wideViewport,
    ThemeData? theme,
    List<String>? events,
  }) {
    return pumpAt(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: PhotoTagEditor(
            photoCount: photoCount,
            tags: tags,
            suggestions: suggestions,
            error: error,
            onAdd: (name) => events?.add('add:$name'),
            onRemove: (tag) => events?.add('remove:${tag.id}'),
          ),
        ),
      ),
      size: size,
      theme: theme,
    );
  }

  Finder field() => find.byKey(const ValueKey('photo_tag_editor_field'));

  testBothViewports('shows the applied tags, others read-only', (
    tester,
    size,
  ) async {
    await pumpEditor(tester, size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('photo_tag_chip_1')), findsOneWidget);
    expect(find.text('sunset · sam'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_tag_chip_remove_1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('photo_tag_chip_remove_12')),
      findsNothing,
    );
  });

  testBothViewports('suggests own tags as the viewer types', (
    tester,
    size,
  ) async {
    await pumpEditor(tester, size: size);

    expect(find.byKey(const ValueKey('photo_tag_suggestion_2')), findsNothing);

    await tester.enterText(field(), 'B');
    await tester.pump();

    expect(tester.takeException(), isNull);
    // "beach" is already applied, so only "birthday" is offered.
    expect(find.byKey(const ValueKey('photo_tag_suggestion_1')), findsNothing);
    expect(
      find.byKey(const ValueKey('photo_tag_suggestion_2')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('photo_tag_suggestion_3')), findsNothing);
  });

  testWidgets('never invents a suggestion', (tester) async {
    await pumpEditor(tester);

    await tester.enterText(field(), 'sunset');
    await tester.pump();

    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets("never suggests another account's tag", (tester) async {
    await pumpEditor(
      tester,
      suggestions: const [
        ..._mine,
        PhotoTagItem(id: '9', name: 'boat', ownerName: 'sam'),
      ],
    );

    await tester.enterText(field(), 'b');
    await tester.pump();

    expect(
      find.byKey(const ValueKey('photo_tag_suggestion_2')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('photo_tag_suggestion_9')), findsNothing);

    await tester.enterText(field(), 'boat');
    await tester.pump();

    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('adds a suggestion, a typed name, and a submitted name', (
    tester,
  ) async {
    final events = <String>[];
    await pumpEditor(tester, events: events);

    await tester.enterText(field(), 'gran');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('photo_tag_suggestion_3')));
    await tester.pump();
    expect(find.text('gran'), findsNothing);

    await tester.enterText(field(), '  picnic ');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('photo_tag_editor_add')));
    await tester.pump();

    await tester.enterText(field(), 'lake');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    expect(events, ['add:grandma', 'add:picnic', 'add:lake']);
  });

  testWidgets('does not add an empty name', (tester) async {
    final events = <String>[];
    await pumpEditor(tester, events: events);

    await tester.enterText(field(), '   ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    expect(events, isEmpty);
  });

  testWidgets('removes an own tag', (tester) async {
    final events = <String>[];
    await pumpEditor(tester, events: events);

    await tester.tap(find.byKey(const ValueKey('photo_tag_chip_remove_1')));
    expect(events, ['remove:1']);
  });

  testWidgets('titles many photos, and shows the empty line and error', (
    tester,
  ) async {
    const customError = Color(0xFF123456);
    final baseTokens = QuarkThemeColor.classic.tokensFor(Brightness.dark);
    final customTheme = QuarkTheme.from(
      baseTokens,
      Brightness.dark,
    ).copyWith(extensions: [baseTokens.copyWith(error: customError)]);

    await pumpEditor(
      tester,
      tags: const [],
      photoCount: 3,
      error: "Couldn't tag the photos.",
      theme: customTheme,
    );

    expect(find.text('Tag 3 photos'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_tag_editor_empty')),
      findsOneWidget,
    );
    final errorFinder = find.byKey(const ValueKey('photo_tag_editor_error'));
    expect(errorFinder, findsOneWidget);
    expect(tester.widget<Text>(errorFinder).style?.color, customError);
  });

  testWidgets('fits 8 suggestions and applied tags in a narrow sheet', (
    tester,
  ) async {
    final applied = [
      for (var i = 1; i <= 6; i++)
        PhotoTagItem(
          id: 'applied-$i',
          name: 'vacation-album-$i',
          ownerName: i.isEven ? 'sam' : null,
        ),
    ];
    final suggestions = [
      for (var i = 1; i <= 10; i++) PhotoTagItem(id: 's-$i', name: 'trip-$i'),
    ];

    await pumpInSheet(
      tester,
      PhotoTagEditor(
        photoCount: 3,
        tags: applied,
        suggestions: suggestions,
        onAdd: (_) {},
        onRemove: (_) {},
      ),
      size: narrowViewport,
    );

    await tester.enterText(field(), 'trip');
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(ListTile), findsNWidgets(PhotoTagEditor.maxSuggestions));
    expect(
      find.byKey(const ValueKey('photo_tag_suggestion_s-8')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('photo_tag_suggestion_s-9')),
      findsNothing,
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('photo_tag_suggestion_s-8')),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
