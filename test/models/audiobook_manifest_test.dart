// cspell:ignore Caladan Arrakis

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/audiobook_manifest.dart';

/// [AudiobookManifest]: parsing `GET /api/v1/playback/audiobook`, converting
/// between aggregate book offsets and per-file offsets, and producing queue
/// tracks and unified chapters (#4932).
void main() {
  final folderBook = AudiobookManifest.fromJson({
    'relPath': '/Audiobooks/Dune/',
    'deviceSerial': 'USB1',
    'title': 'Dune',
    'authors': ['Frank Herbert'],
    'isFolder': true,
    'hasCover': true,
    'durationMs': 1800000,
    'tracks': [
      {
        'relPath': 'Audiobooks/Dune/01 - Caladan.mp3',
        'title': 'Caladan',
        'startMs': 0,
        'durationMs': 600000,
      },
      {
        'relPath': 'Audiobooks/Dune/02 - Arrakis.mp3',
        'title': 'Arrakis',
        'startMs': 600000,
        'durationMs': 600000,
      },
      {
        'relPath': 'Audiobooks/Dune/03 - Desert.mp3',
        'title': 'Desert',
        'startMs': 1200000,
        'durationMs': 600000,
      },
    ],
    'chapters': [
      {
        'title': 'Caladan',
        'trackIndex': 0,
        'startMs': 0,
        'bookMs': 0,
        'durationMs': 600000,
      },
      {
        'title': 'Arrakis',
        'trackIndex': 1,
        'startMs': 0,
        'bookMs': 600000,
        'durationMs': 600000,
      },
      {
        'title': 'Desert',
        'trackIndex': 2,
        'startMs': 0,
        'bookMs': 1200000,
        'durationMs': 600000,
      },
    ],
  });

  test('parses manifest fields, trims slashes, and builds queue tracks', () {
    expect(folderBook.relPath, 'Audiobooks/Dune');
    expect(folderBook.deviceSerial, 'USB1');
    expect(folderBook.serialOrNull, 'USB1');
    expect(folderBook.title, 'Dune');
    expect(folderBook.authorLine, 'Frank Herbert');
    expect(folderBook.isFolder, isTrue);
    expect(folderBook.hasCover, isTrue);
    expect(folderBook.duration, const Duration(minutes: 30));

    final tracks = folderBook.toQueueTracks();
    expect(tracks, hasLength(3));
    expect(tracks[0].relPath, 'Audiobooks/Dune/01 - Caladan.mp3');
    expect(tracks[0].title, 'Caladan');
    expect(tracks[0].album, 'Dune');
    expect(tracks[0].artist, 'Frank Herbert');
    expect(tracks[0].serial, 'USB1');
    expect(tracks[0].hasCover, isTrue);
    expect(folderBook.trackIndexOf('Audiobooks/Dune/02 - Arrakis.mp3'), 1);
    expect(folderBook.trackIndexOf('Other/file.mp3'), -1);

    final chapters = folderBook.chapterItems;
    expect(chapters.map((c) => c.title), ['Caladan', 'Arrakis', 'Desert']);
    expect(chapters.map((c) => c.start), [
      Duration.zero,
      const Duration(minutes: 10),
      const Duration(minutes: 20),
    ]);
  });

  test('locate and bookPositionFor map across chapter files', () {
    expect(folderBook.locate(const Duration(minutes: 15)), (
      trackIndex: 1,
      position: const Duration(minutes: 5),
    ));
    expect(folderBook.locate(const Duration(minutes: 20)), (
      trackIndex: 2,
      position: Duration.zero,
    ));
    expect(folderBook.locate(const Duration(seconds: -5)), (
      trackIndex: 0,
      position: Duration.zero,
    ));
    expect(folderBook.locate(const Duration(minutes: 45)), (
      trackIndex: 2,
      position: const Duration(minutes: 10),
    ));

    expect(
      folderBook.bookPositionFor(1, const Duration(minutes: 5)),
      const Duration(minutes: 15),
    );
    expect(
      folderBook.bookPositionFor(2, const Duration(seconds: 30)),
      const Duration(minutes: 20, seconds: 30),
    );
  });
}
