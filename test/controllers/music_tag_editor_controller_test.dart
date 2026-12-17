import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_tag_editor_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/music_track_tags.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('forTrack loads live tags and sends only the edited patch', () async {
    MusicTagPatch? sentPatch;
    List<({String serial, String relPath})>? sentTracks;

    final controller = MusicTagEditorController.forTrack(
      relPath: 'Music/01.mp3',
      readTags: ({required relPath, serial}) async => const MusicTrackTags(
        relPath: 'Music/01.mp3',
        title: 'So What',
        artist: 'Miles Davis',
        album: 'Kind of Blue',
        genre: 'Jazz',
        trackNo: 1,
        year: 1959,
        editable: true,
      ),
      updateTags: ({tracks, albumKey, required patch}) async {
        sentTracks = tracks;
        sentPatch = patch;
        return const [];
      },
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.loading, isFalse);
    expect(controller.initial?.title, 'So What');
    expect(controller.initial?.year, 1959);

    final ok = await controller.save(const MusicTagPatch(genre: 'Modal Jazz'));
    expect(ok, isTrue);
    expect(sentTracks, [(serial: '', relPath: 'Music/01.mp3')]);
    expect(sentPatch, const MusicTagPatch(genre: 'Modal Jazz'));
  });

  test(
    'forAlbum merges mixed fields and saves via albumKey when all tracks are editable',
    () async {
      String? sentAlbumKey;
      MusicTagPatch? sentPatch;

      final controller = MusicTagEditorController.forAlbum(
        albumKey: 'album-1',
        listAlbumTracks: (_) async => const [
          MusicTrack(relPath: 'Music/01.flac', title: 'One'),
          MusicTrack(relPath: 'Music/02.flac', title: 'Two'),
        ],
        readTags: ({required relPath, serial}) async =>
            relPath.endsWith('01.flac')
            ? const MusicTrackTags(
                relPath: 'Music/01.flac',
                title: 'One',
                artist: 'Band',
                album: 'Debut',
                genre: 'Rock',
                trackNo: 1,
                year: 2020,
                editable: true,
              )
            : const MusicTrackTags(
                relPath: 'Music/02.flac',
                title: 'Two',
                artist: 'Band',
                album: 'Debut',
                genre: 'Pop',
                trackNo: 2,
                year: 2020,
                editable: true,
              ),
        updateTags: ({tracks, albumKey, required patch}) async {
          sentAlbumKey = albumKey;
          sentPatch = patch;
          return const [];
        },
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.trackCount, 2);
      expect(controller.initial?.artist, 'Band');
      expect(controller.initial?.album, 'Debut');
      expect(controller.initial?.year, 2020);
      expect(controller.initial?.mixed, {
        MusicTagField.title,
        MusicTagField.genre,
        MusicTagField.trackNo,
      });

      final ok = await controller.save(const MusicTagPatch(genre: 'Indie'));
      expect(ok, isTrue);
      expect(sentAlbumKey, 'album-1');
      expect(sentPatch, const MusicTagPatch(genre: 'Indie'));
    },
  );

  test('forTrack exposes saveError on API failure', () async {
    final controller = MusicTagEditorController.forTrack(
      relPath: 'Music/01.mp3',
      readTags: ({required relPath, serial}) async =>
          const MusicTrackTags(relPath: 'Music/01.mp3', editable: true),
      updateTags: ({tracks, albumKey, required patch}) async {
        throw const ApiException(403, 'save track info');
      },
    );
    addTearDown(controller.dispose);

    await controller.load();
    final ok = await controller.save(const MusicTagPatch(title: 'Denied'));
    expect(ok, isFalse);
    expect(controller.saveError, isA<ApiException>());
  });
}
