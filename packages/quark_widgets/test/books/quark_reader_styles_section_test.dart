import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Tests `QuarkReaderStylesSection` (#4863): built-in and saved style chips,
/// edited state with "Update style", save/rename/delete callbacks, keys,
/// viewports, tooltips, and token usage.
void main() {
  final sampleStyles = [
    BookReaderStyleItem(
      id: 'standard',
      name: 'Standard',
      previewFaces: [
        (QuarkTokens.light.background, QuarkTokens.light.foreground),
        (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
      ],
      isBuiltIn: true,
    ),
    const BookReaderStyleItem(
      id: 'night',
      name: 'Night',
      previewFaces: [(Color(0xFF000000), Color(0xFFC8A97E))],
      isBuiltIn: true,
    ),
    const BookReaderStyleItem(
      id: 'evening',
      name: 'Evening',
      previewFaces: [(Color(0xFFF4E6C9), Color(0xFF4A3520))],
    ),
    const BookReaderStyleItem(
      id: 'commute',
      name: 'Commute',
      previewFaces: [(Color(0xFFFFFFFF), Color(0xFF000000))],
      fontWeight: FontWeight.w700,
    ),
  ];

  testWidgets('renders every documented key and hides menus on built-ins', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkReaderStylesSection(
          styles: sampleStyles,
          selectedId: 'evening',
          onSelect: (_) {},
          onSaveAsStyle: () {},
          onRename: (_) {},
          onDelete: (_) {},
        ),
      ),
    );

    for (final style in sampleStyles) {
      expect(find.byKey(ValueKey('reader_style_${style.id}')), findsOneWidget);
      if (style.isBuiltIn) {
        expect(
          find.byKey(ValueKey('reader_style_menu_${style.id}')),
          findsNothing,
        );
      } else {
        expect(
          find.byKey(ValueKey('reader_style_menu_${style.id}')),
          findsOneWidget,
        );
      }
    }
    expect(find.byKey(const ValueKey('reader_style_save')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader_style_edited')), findsNothing);
    expect(find.byKey(const ValueKey('reader_style_update')), findsNothing);
  });

  testWidgets('fires onSelect and onSaveAsStyle once per tap', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkReaderStylesSection(
          styles: sampleStyles,
          selectedId: 'standard',
          onSelect: (id) => events.add('select:$id'),
          onSaveAsStyle: () => events.add('save'),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('reader_style_night')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('reader_style_save')));
    await tester.pump();

    expect(events, ['select:night', 'save']);
  });

  testWidgets('shows Edited and Update style when edited and updatable', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkReaderStylesSection(
          styles: sampleStyles,
          selectedId: 'evening',
          isEdited: true,
          onSelect: (_) {},
          onSaveAsStyle: () {},
          onUpdateSelected: () => events.add('update'),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('reader_style_edited')), findsOneWidget);
    expect(find.text('Edited'), findsOneWidget);
    expect(find.byKey(const ValueKey('reader_style_update')), findsOneWidget);
    expect(find.text('Update style'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader_style_update')));
    await tester.pump();
    expect(events, ['update']);
  });

  testWidgets(
    'shows Edited without Update style when onUpdateSelected is null',
    (tester) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkReaderStylesSection(
            styles: sampleStyles,
            selectedId: 'night',
            isEdited: true,
            onSelect: (_) {},
            onSaveAsStyle: () {},
          ),
        ),
      );

      expect(find.byKey(const ValueKey('reader_style_edited')), findsOneWidget);
      expect(find.byKey(const ValueKey('reader_style_update')), findsNothing);
    },
  );

  testWidgets('fires rename and delete from saved style menu', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkReaderStylesSection(
          styles: sampleStyles,
          selectedId: 'evening',
          onSelect: (_) {},
          onRename: (id) => events.add('rename:$id'),
          onDelete: (id) => events.add('delete:$id'),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('reader_style_menu_evening')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader_style_rename_evening')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('reader_style_menu_commute')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader_style_delete_commute')));
    await tester.pumpAndSettle();

    expect(events, ['rename:evening', 'delete:commute']);
  });

  testWidgets('shows loader when busy, limit note at limit, and caller error', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkReaderStylesSection(
          styles: sampleStyles,
          isBusy: true,
          atLimit: true,
          error: "Couldn't save your styles.",
          onSelect: (_) {},
          onSaveAsStyle: () {},
        ),
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(
      find.text('You have reached the limit of 20 saved styles.'),
      findsOneWidget,
    );
    expect(find.text("Couldn't save your styles."), findsOneWidget);
    final saveButton = tester.widget<ButtonStyleButton>(
      find.byKey(const ValueKey('reader_style_save')),
    );
    expect(saveButton.onPressed, isNull);
  });

  testWidgets('disables Save button when onSaveAsStyle is omitted', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkReaderStylesSection(styles: sampleStyles, onSelect: (_) {}),
      ),
    );

    final saveButton = tester.widget<ButtonStyleButton>(
      find.byKey(const ValueKey('reader_style_save')),
    );
    expect(saveButton.onPressed, isNull);
  });

  testWidgets('every icon-only button carries a tooltip', (tester) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkReaderStylesSection(
          styles: sampleStyles,
          onSelect: (_) {},
          onRename: (_) {},
          onDelete: (_) {},
        ),
      ),
    );

    for (final button in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(button.tooltip, isNotNull);
    }
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: chip colors come from QuarkTokens', (tester) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkReaderStylesSection(
            styles: sampleStyles,
            selectedId: 'evening',
            onSelect: (_) {},
          ),
        ),
        brightness: brightness,
      );

      expect(tester.takeException(), isNull);
      final unselected = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('reader_style_night')),
      );
      final selected = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('reader_style_evening')),
      );
      expect((unselected.decoration as BoxDecoration).color, tokens.card);
      expect(
        (selected.decoration as BoxDecoration).color,
        tokens.primary.withValues(alpha: 0.12),
      );
    });
  }

  testBothViewports('lays out cleanly with long names and 25 styles', (
    tester,
    size,
  ) async {
    final many = [
      ...sampleStyles,
      for (var i = 0; i < 21; i++)
        BookReaderStyleItem(
          id: 'extra-$i',
          name: 'Weekend reading style $i ' * 5,
          previewFaces: const [(Color(0xFFF8F4EA), Color(0xFF2B2924))],
        ),
    ];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkReaderStylesSection(
          styles: many,
          selectedId: 'extra-0',
          isEdited: true,
          onSelect: (_) {},
          onSaveAsStyle: () {},
          onUpdateSelected: () {},
          onRename: (_) {},
          onDelete: (_) {},
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });
}
