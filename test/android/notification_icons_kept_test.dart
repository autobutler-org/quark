import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Android's release shrinker drops a drawable that is only named in a string.
/// audio_service finds its notification icons that way, and a notification
/// with no icon crashes the app when a song starts.
void main() {
  test('the release build keeps the media notification icons', () {
    final keep = RegExp(r'tools:keep="@([^"]+)"')
        .firstMatch(
          File('android/app/src/main/res/raw/keep.xml').readAsStringSync(),
        )!
        .group(1)!;
    final kept = RegExp('^${keep.replaceAll('*', '.*')}\$');
    final small = RegExp("androidNotificationIcon: '([^']+)'")
        .firstMatch(
          File('lib/services/media_session_io.dart').readAsStringSync(),
        )!
        .group(1)!;

    for (final icon in [
      small,
      for (final control in [
        MediaControl.play,
        MediaControl.pause,
        MediaControl.stop,
        MediaControl.skipToNext,
        MediaControl.skipToPrevious,
        MediaControl.rewind,
        MediaControl.fastForward,
      ])
        control.androidIcon,
    ]) {
      expect(icon, matches(kept));
    }
  });
}
