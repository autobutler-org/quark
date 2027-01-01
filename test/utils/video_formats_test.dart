import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/video_formats.dart';

void main() {
  // #6089: every old home-video format gets the format sentence when it
  // fails, instead of a black player or the generic error.
  const homeVideoFormats = [
    '.wmv',
    '.asf',
    '.avi',
    '.mpg',
    '.mpeg',
    '.flv',
    '.3gp',
    '.3g2',
  ];

  test('every old home-video format is refused by its format', () {
    for (final ext in homeVideoFormats) {
      expect(
        VideoFormats.refusedByFormat('Birthday 2004$ext'),
        isTrue,
        reason: ext,
      );
      expect(
        VideoFormats.refusedByFormat('TAPE1${ext.toUpperCase()}'),
        isTrue,
        reason: '$ext in capitals',
      );
    }
  });

  test('every home-video format opens in the video viewer', () {
    for (final ext in homeVideoFormats) {
      expect(fileKindForName('clip$ext'), FileKind.video, reason: ext);
    }
  });

  test('formats browsers play are not refused by their format', () {
    for (final name in ['clip.mp4', 'clip.webm', 'clip.m4v', 'clip.ts']) {
      expect(VideoFormats.refusedByFormat(name), isFalse, reason: name);
    }
    // The extension, not a name that merely contains it.
    expect(VideoFormats.refusedByFormat('avi-notes.mp4'), isFalse);
  });
}
