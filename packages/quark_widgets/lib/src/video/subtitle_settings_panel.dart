import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../core/quark_segmented_choice.dart';
import '../layout/quark_section.dart';
import '../models/subtitle_appearance.dart';
import '../models/subtitle_track_option.dart';
import '../theme/quark_tokens.dart';
import 'subtitle_settings_panel/subtitle_track_tile.dart';

/// The video player's subtitle choices: which track is on (Off, then each
/// track), and how its text looks: size, color, and an outline or a box.
///
/// It decides nothing itself: the caller owns the selected track and the
/// appearance, and is called back with each change. Tracks carrying an
/// `unavailableReason` are shown disabled with that explanation and cannot be
/// picked. The track list shows a loader while [isLoading], [error] when the
/// tracks could not be listed, and a sentence when there are none; Off is
/// always there. Put it in a sheet or a dialog; it scrolls when it does not
/// fit.
///
/// Key prefixes: `subtitle_track_off` on Off, `subtitle_track_<id>` on each
/// track, `subtitle_size_<name>`, `subtitle_color_<name>` and
/// `subtitle_edge_<name>` on the appearance segments (such as
/// `subtitle_size_large`), and `subtitle_tracks_loading`,
/// `subtitle_tracks_error` and `subtitle_tracks_empty` on those states.
///
/// ```dart
/// SubtitleSettingsPanel(
///   tracks: const [SubtitleTrackOption(id: 'en', label: 'English')],
///   selectedId: 'en',
///   appearance: const SubtitleAppearance(),
///   onTrackSelected: controller.select,
///   onAppearanceChanged: controller.setAppearance,
/// );
/// ```
class SubtitleSettingsPanel extends StatelessWidget {
  /// Creates the panel with [selectedId] on, or Off when it is null.
  const SubtitleSettingsPanel({
    required this.tracks,
    required this.selectedId,
    required this.appearance,
    required this.onTrackSelected,
    required this.onAppearanceChanged,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The tracks to offer after Off, in the order to list them.
  final List<SubtitleTrackOption> tracks;

  /// The id of the track on now; null is Off.
  final String? selectedId;

  /// How subtitle text looks now.
  final SubtitleAppearance appearance;

  /// Called with the picked track's id, or null for Off.
  final ValueChanged<String?> onTrackSelected;

  /// Called with the appearance after one of its parts changed.
  final ValueChanged<SubtitleAppearance> onAppearanceChanged;

  /// Whether the tracks are still being listed.
  final bool isLoading;

  /// Why the tracks could not be listed, written by the caller. Null when
  /// they were.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final muted = TextStyle(color: tokens.mutedForeground);
    final error = this.error;
    return SingleChildScrollView(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingLg,
        children: [
          QuarkSection(
            title: 'Subtitles',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SubtitleTrackTile(
                  key: const ValueKey('subtitle_track_off'),
                  label: 'Off',
                  selected: selectedId == null,
                  onTap: () => onTrackSelected(null),
                ),
                for (final track in tracks)
                  SubtitleTrackTile(
                    key: ValueKey('subtitle_track_${track.id}'),
                    label: track.label,
                    detail: track.detail,
                    unavailableReason: track.unavailableReason,
                    selected: track.isAvailable && selectedId == track.id,
                    onTap: track.isAvailable
                        ? () => onTrackSelected(track.id)
                        : null,
                  ),
                if (isLoading)
                  Padding(
                    key: const ValueKey('subtitle_tracks_loading'),
                    padding: EdgeInsets.all(tokens.spacingSm),
                    child: const Center(child: QuarkLoader(size: 20)),
                  )
                else if (error != null)
                  Padding(
                    padding: EdgeInsets.all(tokens.spacingSm),
                    child: Text(
                      error,
                      key: const ValueKey('subtitle_tracks_error'),
                      style: TextStyle(color: tokens.error),
                    ),
                  )
                else if (tracks.isEmpty)
                  Padding(
                    padding: EdgeInsets.all(tokens.spacingSm),
                    child: Text(
                      'No subtitles found for this video.',
                      key: const ValueKey('subtitle_tracks_empty'),
                      style: muted,
                    ),
                  ),
              ],
            ),
          ),
          QuarkSection(
            title: 'Size',
            child: QuarkSegmentedChoice<SubtitleSize>(
              segments: [
                for (final size in SubtitleSize.values)
                  ButtonSegment(
                    value: size,
                    label: Text(
                      size.label,
                      key: ValueKey('subtitle_size_${size.name}'),
                    ),
                  ),
              ],
              selected: appearance.size,
              onChanged: (size) =>
                  onAppearanceChanged(appearance.copyWith(size: size)),
            ),
          ),
          QuarkSection(
            title: 'Color',
            child: QuarkSegmentedChoice<SubtitleColor>(
              segments: [
                for (final color in SubtitleColor.values)
                  ButtonSegment(
                    value: color,
                    label: Text(
                      color.label,
                      key: ValueKey('subtitle_color_${color.name}'),
                    ),
                  ),
              ],
              selected: appearance.color,
              onChanged: (color) =>
                  onAppearanceChanged(appearance.copyWith(color: color)),
            ),
          ),
          QuarkSection(
            title: 'Background',
            child: QuarkSegmentedChoice<SubtitleEdge>(
              segments: [
                for (final edge in SubtitleEdge.values)
                  ButtonSegment(
                    value: edge,
                    label: Text(
                      edge.label,
                      key: ValueKey('subtitle_edge_${edge.name}'),
                    ),
                  ),
              ],
              selected: appearance.edge,
              onChanged: (edge) =>
                  onAppearanceChanged(appearance.copyWith(edge: edge)),
            ),
          ),
        ],
      ),
    );
  }
}
