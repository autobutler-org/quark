import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The [MusicMiniPlayer] bar showing the voice message [player] is on (#5838):
/// whose it is, how far along, and what was skipped before it.
///
/// `MusicPlayerBarHost` shows it in place of the music's bar and rebuilds it as
/// [player] changes. Tapping it calls [onOpen] with the message.
class ChatVoiceBar extends StatelessWidget {
  /// The bar for [track], the message [player] is on.
  const ChatVoiceBar({
    required this.player,
    required this.track,
    required this.onOpen,
    super.key,
  });

  /// The app's voice message player.
  final ChatVoicePlayerController player;

  /// The message shown.
  final ChatVoiceTrack track;

  /// Goes to the message.
  final ValueChanged<ChatVoiceTrack> onOpen;

  @override
  Widget build(BuildContext context) => MusicMiniPlayer(
    title: track.author,
    subtitle: ChatVoiceItem.label,
    isPlaying: player.playing,
    isLoading: player.loading,
    error: player.notice,
    progress: player.progress,
    coverBuilder: (context) =>
        Icon(QuarkIcons.mic, color: QuarkTokens.of(context).mutedForeground),
    coverLabel: ChatVoiceItem.label,
    openLabel: 'Go to message',
    speed: player.speed,
    onSpeed: player.cycleSpeed,
    onPlayPause: () => unawaited(player.togglePlay()),
    onNext: player.hasNext ? player.next : null,
    onOpen: () => onOpen(track),
    onClose: () => unawaited(player.close()),
  );
}
