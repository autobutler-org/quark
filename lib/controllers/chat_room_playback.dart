import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/utils/yield_playback.dart';

/// Pauses the app's music, voice message and video each time this device joins
/// a voice room (#5943), so that people are heard and don't hear them. Call
/// once at startup; the players are the app's unless given.
///
/// Nothing plays on by itself afterwards, and what is started in the room is
/// left alone, a reconnect included. Read Aloud and the music behind a
/// slideshow live with their pages, and follow [rooms] themselves.
void pausePlaybackOnJoin(
  ChatRoomController rooms, {
  MusicPlayerController? music,
  ChatVoicePlayerController? voice,
  VideoWindowController? video,
}) {
  (voice ?? ChatVoicePlayerController.instance).yieldTo(
    rooms,
    () => rooms.isIn,
  );
  yieldPlayback(rooms, () => rooms.isIn, () {
    (music ?? MusicPlayerController.instance).pause();
    (video ?? VideoWindowController.instance).pause();
  });
}
