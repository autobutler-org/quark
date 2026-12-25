import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark/controllers/lyrics_lookup_controller.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/widgets/audio_player/lyrics_editor_dialog_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The audio player's lyrics: [lyrics]' lines in a `MusicLyricsView`, kept
/// at [player]'s position, and tapping a synced line seeks [player] there.
/// With no [player], while a track loads, the lines stay at their start.
///
/// A track with no lyrics shows `LyricsLookupPanel` instead when [lookup]
/// says the household allows looking them up online: the offer, the details
/// to confirm, and what was found. Save is offered only where the person may
/// change the track's folder.
///
/// Where the person may change the track's folder, a track with no lyrics
/// also offers **Add lyrics** and one with lyrics an edit button, each
/// opening the lyrics editor (#5445).
class AudioLyricsPanel extends StatelessWidget {
  /// Creates the panel for [lyrics] following [player].
  const AudioLyricsPanel({
    required this.lyrics,
    this.lookup,
    this.player,
    super.key,
  });

  /// The lyrics to show.
  final LyricsController lyrics;

  /// The online lookup for the track, or null to never offer one.
  final LyricsLookupController? lookup;

  /// The player whose position the lines follow, or null.
  final MusicEngine? player;

  @override
  Widget build(BuildContext context) {
    final player = this.player;
    final lookup = this.lookup;
    return ListenableBuilder(
      listenable: Listenable.merge([lyrics, ?lookup, ?player]),
      builder: (context, _) {
        final onEdit = lyrics.editable
            ? () => showLyricsEditor(context, lyrics: lyrics)
            : null;
        return lookup != null &&
                lookup.enabled &&
                !lyrics.isLoading &&
                lyrics.error == null &&
                lyrics.lines.isEmpty
            ? LyricsLookupPanel(
                key: const ValueKey('audio_player_lyrics_lookup'),
                stage: lookup.stage,
                details: lookup.details,
                service: lookup.service,
                host: lookup.host,
                lines: lookup.lines,
                isSaving: lookup.isSaving,
                error: lookup.error,
                onStart: lookup.start,
                onSearch: lookup.search,
                onSave: lyrics.editable ? lookup.save : null,
                onCancel: lookup.cancel,
                onAdd: onEdit,
              )
            : MusicLyricsView(
                key: const ValueKey('audio_player_lyrics_view'),
                lines: lyrics.lines,
                synced: lyrics.synced,
                isLoading: lyrics.isLoading,
                error: lyrics.error,
                position: player?.value.position ?? Duration.zero,
                onSeek: player?.seekTo,
                onAdd: onEdit,
                onEdit: onEdit,
              );
      },
    );
  }
}
