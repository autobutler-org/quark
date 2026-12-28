import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../layout/quark_bar_icon_button.dart';
import '../models/chat_voice_item.dart';
import '../music/music_waveform_scrubber.dart';
import '../theme/quark_tokens.dart';
import 'quark_voice_message/voice_pick_button.dart';

/// A voice message in a chat thread (#5837): play and pause, its waveform,
/// and its length.
///
/// It shows no file name and has no save buttons; saving is in the message's
/// menu. The waveform is a [MusicWaveformScrubber], so it seeks by a tap, a
/// drag, the arrow keys, and a screen reader's increase and decrease. The
/// time is the message's length until it has been played or moved, then
/// where it is. The caller plays: this widget only says what was asked for.
/// Nothing animates, so there is nothing to reduce for reduced motion.
///
/// While a range of voice messages is being picked (#5839), [onPick] turns
/// the whole row into one button that picks it, and [isPicked] outlines the
/// ones in the range. Nothing plays or seeks then.
///
/// Key prefixes: `voice_message_<id>` on the row, `voice_message_play_<id>`
/// on the play and pause button, `voice_message_wave_<id>` on the waveform,
/// `voice_message_time_<id>` on the time and `voice_message_pick_<id>` on the
/// button [onPick] makes.
///
/// ```dart
/// QuarkVoiceMessage(
///   id: item.id,
///   voice: item.voice!,
///   position: player.positionOf(item.id),
///   isPlaying: player.isPlaying(item.id),
///   onTogglePlay: () => player.toggle(item),
///   onSeek: (to) => player.seek(item, to),
/// )
/// ```
class QuarkVoiceMessage extends StatelessWidget {
  /// Creates the row for [voice], the attachment called [id].
  const QuarkVoiceMessage({
    required this.id,
    required this.voice,
    required this.onTogglePlay,
    required this.onSeek,
    this.position = Duration.zero,
    this.isPlaying = false,
    this.isLoading = false,
    this.onPick,
    this.isPicked = false,
    super.key,
  });

  /// The attachment's id, which the keys carry.
  final String id;

  /// The recording's length and waveform.
  final ChatVoiceItem voice;

  /// Where playback is, zero at the start.
  final Duration position;

  /// Whether it is playing now.
  final bool isPlaying;

  /// Whether it is being fetched to play. A `QuarkLoader` takes the place of
  /// the button.
  final bool isLoading;

  /// Called when play or pause is pressed.
  final VoidCallback onTogglePlay;

  /// Called with the moment the waveform was moved to.
  final ValueChanged<Duration> onSeek;

  /// Called when the row is tapped while a range is being picked. Null when
  /// none is, and the row plays.
  final VoidCallback? onPick;

  /// Whether it is in the range being picked.
  final bool isPicked;

  /// The widest the row is drawn.
  static const double maxWidth = 320;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final shown = position > Duration.zero ? position : voice.duration;
    final onPick = this.onPick;
    final row = Row(
      children: [
        if (isLoading)
          const SizedBox.square(
            dimension: kMinInteractiveDimension,
            child: Center(child: QuarkLoader(size: 20)),
          )
        else
          QuarkBarIconButton(
            key: ValueKey('voice_message_play_$id'),
            icon: isPlaying ? QuarkIcons.pause : QuarkIcons.play_arrow,
            tooltip: isPlaying ? 'Pause' : 'Play voice message',
            onPressed: onTogglePlay,
          ),
        SizedBox(width: tokens.spacingSm),
        Expanded(
          child: MusicWaveformScrubber(
            key: ValueKey('voice_message_wave_$id'),
            peaks: voice.levels,
            position: position,
            duration: voice.duration,
            onSeek: onSeek,
          ),
        ),
        SizedBox(width: tokens.spacingSm),
        ExcludeSemantics(
          child: Text(
            ChatVoiceItem.clock(shown),
            key: ValueKey('voice_message_time_$id'),
            style: TextStyle(
              color: tokens.mutedForeground,
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: Semantics(
          key: ValueKey('voice_message_$id'),
          container: true,
          explicitChildNodes: onPick == null,
          label: ChatVoiceItem.label,
          value: ChatVoiceItem.spoken(voice.duration),
          button: onPick == null ? null : true,
          selected: onPick == null ? null : isPicked,
          onTap: onPick,
          child: onPick == null
              ? row
              : VoicePickButton(
                  key: ValueKey('voice_message_pick_$id'),
                  isPicked: isPicked,
                  onPick: onPick,
                  child: row,
                ),
        ),
      ),
    );
  }
}
