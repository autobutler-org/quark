import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_tag_editor_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/music_track_tags.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/music/music_tag_editor_dialog_host.dart';
import 'package:quark/widgets/music/music_track_list.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  Widget app(Widget child) => MaterialApp(
    theme: QuarkTheme.light(themeColor: QuarkThemeColor.blue),
    home: Scaffold(body: child),
  );

  testWidgets(
    'FileMenu offers Edit info enabled for MP3 and disabled with tooltip for WAV',
    (tester) async {
      FileMenuAction? dispatched;
      late List<QuarkMenuEntry> mp3Entries;
      late List<QuarkMenuEntry> wavEntries;
      late List<QuarkMenuEntry> txtEntries;

      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) {
              FileMenu menuFor(String name) => FileMenu(
                item: FileNode(
                  name: name,
                  size: 1024,
                  isDir: false,
                  deviceName: 'Internal',
                  devicePath: '/',
                  deviceSerial: '',
                  dirPath: '',
                ),
                menuActions: FileBrowserView.defaultMenuActions,
                extractingPaths: const {},
                inArchive: false,
                isSearchMode: false,
                onDispatchMenuAction: (_, _, action) => dispatched = action,
              );
              mp3Entries = menuFor('song.mp3').entries(context);
              wavEntries = menuFor('raw.wav').entries(context);
              txtEntries = menuFor('notes.txt').entries(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      final mp3Edit = mp3Entries.firstWhere((e) => e.label == 'Edit info');
      expect(mp3Edit.onSelected, isNotNull);
      expect(mp3Edit.tooltip, isNull);
      mp3Edit.onSelected!.call();
      expect(dispatched, FileMenuAction.editMusicInfo);

      final wavEdit = wavEntries.firstWhere((e) => e.label == 'Edit info');
      expect(wavEdit.onSelected, isNull);
      expect(wavEdit.tooltip, 'Tag editing is not supported for WAV files');

      expect(txtEntries.where((e) => e.label == 'Edit info'), isEmpty);
    },
  );

  testWidgets(
    'MusicTrackList enables Edit info on FLAC and disables it with tooltip on WAV',
    (tester) async {
      final edited = <MusicTrack>[];
      await tester.pumpWidget(
        app(
          MusicTrackList(
            tracks: const [
              MusicTrack(relPath: 'a.flac', title: 'FLAC Track'),
              MusicTrack(relPath: 'b.wav', title: 'WAV Track'),
            ],
            onTap: (_) {},
            onEditInfo: edited.add,
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('music_track_menu_a.flac')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('music_track_edit_info_a.flac')),
      );
      await tester.pumpAndSettle();
      expect(edited.single.relPath, 'a.flac');

      await tester.tap(find.byKey(const ValueKey('music_track_menu_b.wav')));
      await tester.pumpAndSettle();
      final wavItem = tester.widget<PopupMenuItem<int>>(
        find.byKey(const ValueKey('music_track_edit_info_b.wav')),
      );
      expect(wavItem.enabled, isFalse);
      expect(
        find.byTooltip('Tag editing is not supported for WAV files'),
        findsOneWidget,
      );
    },
  );

  testWidgets('MusicTagEditorDialogHost loads, edits, and saves tags', (
    tester,
  ) async {
    MusicTagPatch? savedPatch;
    final controller = MusicTagEditorController.forTrack(
      relPath: 'song.mp3',
      readTags: ({required relPath, serial}) async => const MusicTrackTags(
        relPath: 'song.mp3',
        title: 'Old',
        artist: 'Old Artist',
        editable: true,
      ),
      updateTags: ({tracks, albumKey, required patch}) async {
        savedPatch = patch;
        return const [];
      },
    );
    addTearDown(controller.dispose);

    bool? result;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              result = await showMusicTagEditor(
                context,
                controller: controller,
                subtitle: 'song.mp3',
                disposeController: false,
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('music_tag_field_title')),
      'New Title',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('music_tag_editor_save')));
    await tester.pumpAndSettle();

    expect(result, isTrue);
    expect(savedPatch, const MusicTagPatch(title: 'New Title'));
  });
}
