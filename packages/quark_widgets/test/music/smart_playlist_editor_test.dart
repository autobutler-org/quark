import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Plain-language smart playlist editor: presets, rule editing, match count,
/// and responsive narrow/wide layout.
void main() {
  testBothViewports(
    'renders plain-language starter presets, summary, and callbacks',
    (tester, size) async {
      var draft = defaultSmartPlaylistPresets.first.draft;
      var saved = 0;
      var canceled = 0;

      await pumpAt(
        tester,
        StatefulBuilder(
          builder: (context, setState) => SmartPlaylistEditor(
            draft: draft,
            previewCount: 18,
            onDraftChanged: (next) => setState(() => draft = next),
            onSave: () => saved++,
            onCancel: () => canceled++,
          ),
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('smart_playlist_editor')),
        findsOneWidget,
      );
      expect(find.text('New smart playlist'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('smart_playlist_plain_summary')),
          matching: find.text('Songs I played in the last month'),
        ),
        findsOneWidget,
      );
      expect(find.text('Matches 18 songs'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('smart_playlist_preset_forgotten_favorites')),
      );
      await tester.pumpAndSettle();
      expect(draft.name, 'Forgotten favorites');
      expect(draft.rules.length, 2);

      final addRule = find.byKey(const ValueKey('smart_playlist_add_rule'));
      await tester.ensureVisible(addRule);
      await tester.pumpAndSettle();
      await tester.tap(addRule);
      await tester.pumpAndSettle();
      expect(draft.rules.length, 3);

      await tester.tap(find.byKey(const ValueKey('smart_playlist_save')));
      await tester.pump();
      expect(saved, 1);

      await tester.tap(find.byKey(const ValueKey('smart_playlist_cancel')));
      await tester.pump();
      expect(canceled, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'renders preview spinner, error text, and disables save when blank',
    (tester, size) async {
      var saved = 0;

      await pumpAt(
        tester,
        SmartPlaylistEditor(
          draft: const SmartPlaylistDraft(name: ''),
          isEditing: true,
          isPreviewing: true,
          error: 'You already have a playlist with that name.',
          onDraftChanged: (_) {},
          onSave: () => saved++,
          onCancel: () {},
        ),
        size: size,
      );

      expect(find.text('Edit smart playlist'), findsOneWidget);
      expect(find.text('Checking library…'), findsOneWidget);
      expect(
        find.text('You already have a playlist with that name.'),
        findsOneWidget,
      );
      expect(find.byType(QuarkLoader), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('smart_playlist_save')));
      await tester.pump();
      expect(saved, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
