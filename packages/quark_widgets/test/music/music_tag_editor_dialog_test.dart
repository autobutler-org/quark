import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Covers [MusicTagEditorDialog] and [MusicTagValues.merge]: single-track edits,
/// multi-track mixed fields, partial patches, validation, error and submitting
/// states, and both viewport widths.
void main() {
  test(
    'MusicTagValues.merge keeps shared values and marks disagreeing fields',
    () {
      final merged = MusicTagValues.merge(const [
        MusicTagValues(
          title: 'So What',
          artist: 'Miles Davis',
          albumArtist: 'Miles Davis',
          album: 'Kind of Blue',
          genre: 'Jazz',
          trackNo: 1,
          discNo: 1,
          year: 1959,
        ),
        MusicTagValues(
          title: 'Freddie Freeloader',
          artist: 'Miles Davis',
          albumArtist: 'Miles Davis',
          album: 'Kind of Blue',
          genre: 'Modal Jazz',
          trackNo: 2,
          discNo: 1,
          year: 1959,
        ),
      ]);

      expect(merged.artist, 'Miles Davis');
      expect(merged.albumArtist, 'Miles Davis');
      expect(merged.album, 'Kind of Blue');
      expect(merged.discNo, 1);
      expect(merged.year, 1959);
      expect(merged.title, isEmpty);
      expect(merged.genre, isEmpty);
      expect(merged.trackNo, isNull);
      expect(merged.mixed, {
        MusicTagField.title,
        MusicTagField.genre,
        MusicTagField.trackNo,
      });
    },
  );

  testBothViewports('renders pre-filled fields and emits only changed fields', (
    tester,
    size,
  ) async {
    final saved = <MusicTagPatch>[];
    await pumpAt(
      tester,
      MusicTagEditorDialog(
        subtitle: '01 So What.flac',
        initial: const MusicTagValues(
          title: 'So What',
          artist: 'Miles Davis',
          albumArtist: 'Miles Davis',
          album: 'Kind of Blue',
          genre: 'Jazz',
          trackNo: 1,
          discNo: 1,
          year: 1959,
        ),
        onSave: saved.add,
        onCancel: () {},
      ),
      size: size,
    );

    expect(find.text('Edit info'), findsOneWidget);
    expect(find.text('01 So What.flac'), findsOneWidget);

    // Save button starts disabled until something changes.
    final saveButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('music_tag_editor_save')),
    );
    expect(saveButton.onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('music_tag_field_album')),
      'Kind of Blue (Remastered)',
    );
    await tester.enterText(
      find.byKey(const ValueKey('music_tag_field_year')),
      '1997',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('music_tag_editor_save')));
    await tester.pump();

    expect(saved, const [
      MusicTagPatch(album: 'Kind of Blue (Remastered)', year: 1997),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'multi-track edit shows Mixed and leaves untouched mixed fields null',
    (tester) async {
      final saved = <MusicTagPatch>[];
      await pumpAt(
        tester,
        MusicTagEditorDialog(
          title: 'Edit album info',
          subtitle: '5 tracks',
          initial: const MusicTagValues(
            artist: 'Miles Davis',
            album: 'Kind of Blue',
            genre: 'Rock',
            mixed: {MusicTagField.title, MusicTagField.trackNo},
          ),
          onSave: saved.add,
          onCancel: () {},
        ),
      );

      expect(find.text('Mixed'), findsNWidgets(2));

      // Edit only genre; title and trackNo must stay null in the patch.
      await tester.enterText(
        find.byKey(const ValueKey('music_tag_field_genre')),
        'Jazz',
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('music_tag_editor_save')));
      await tester.pump();

      expect(saved, const [MusicTagPatch(genre: 'Jazz')]);
    },
  );

  testWidgets('submitting state shows QuarkLoader and error renders cleanly', (
    tester,
  ) async {
    var canceled = false;
    await pumpAt(
      tester,
      MusicTagEditorDialog(
        initial: const MusicTagValues(title: 'Song'),
        isSubmitting: true,
        error: "Couldn't save the track info.",
        onSave: (_) {},
        onCancel: () => canceled = true,
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text("Couldn't save the track info."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music_tag_editor_cancel')));
    await tester.pump();
    expect(canceled, isFalse);
  });
}
