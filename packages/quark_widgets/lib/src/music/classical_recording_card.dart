import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/classical_music_models.dart';
import '../theme/quark_tokens.dart';
import 'classical_recording_card/classical_movement_row.dart';
import 'music_cover_art.dart';

/// A scannable card representing one recording of a classical work, showing its
/// performers, release year, movement count, total time, a one-tap **Play whole
/// work** button, and its ordered movements.
///
/// Recordings with more than [collapsedLimit] movements show the first
/// [collapsedLimit] until the caller flips [expanded] via [onToggleExpanded].
///
/// Key prefixes: `classical_recording_<recordingKey>` on the card,
/// `classical_recording_play_<recordingKey>` on the play button,
/// `classical_recording_album_<recordingKey>` on the album link button,
/// `classical_recording_expand_<recordingKey>` on the expand toggle,
/// `classical_recording_performer_<recordingKey>_<name>` on each performer
/// link, and `classical_movement_<path>` on each movement row.
///
/// ```dart
/// ClassicalRecordingCard(
///   recording: recording,
///   onPlayWork: () => playRecording(recording),
///   onMovementTap: (m) => playFromMovement(recording, m),
/// );
/// ```
class ClassicalRecordingCard extends StatelessWidget {
  /// Creates a recording card for [recording].
  const ClassicalRecordingCard({
    required this.recording,
    required this.onPlayWork,
    required this.onMovementTap,
    this.coverBuilder,
    this.onOpenAlbum,
    this.onPerformerTap,
    this.expanded = false,
    this.onToggleExpanded,
    this.collapsedLimit = 8,
    super.key,
  });

  /// Recording metadata and ordered movement tracks.
  final ClassicalRecordingItem recording;

  /// Builds cover art for the recording. Null shows the placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called when **Play whole work** is tapped.
  final VoidCallback onPlayWork;

  /// Called when an individual movement row is tapped.
  final ValueChanged<ClassicalMovementItem> onMovementTap;

  /// Optional callback when **Open album** is tapped.
  final VoidCallback? onOpenAlbum;

  /// Called with a performer's name when their link is tapped. Null, or a
  /// recording with no tagged performer, shows no links.
  final ValueChanged<String>? onPerformerTap;

  /// Whether all movements are shown when there are more than [collapsedLimit].
  final bool expanded;

  /// Called when the user toggles **Show all N movements** / **Show fewer**.
  final VoidCallback? onToggleExpanded;

  /// Maximum movements shown before collapsing behind an expand toggle.
  final int collapsedLimit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final movements = recording.movements;
    final performers = recording.performers;
    final showNumbers =
        movements.length > 1 ||
        movements.any((m) => m.movementName.trim().isNotEmpty);
    final canCollapse =
        movements.length > collapsedLimit && onToggleExpanded != null;
    final visibleMovements = canCollapse && !expanded
        ? movements.take(collapsedLimit).toList()
        : movements;

    final metaParts = <String>[
      if (recording.year > 0) '${recording.year}',
      if (showNumbers)
        '${movements.length} '
            '${movements.length == 1 ? 'movement' : 'movements'}',
      if (recording.duration != null && recording.duration! > Duration.zero)
        _formatTotalDuration(recording.duration!),
      if (recording.albumTitle.trim().isNotEmpty)
        'From "${recording.albumTitle.trim()}"',
    ];

    return DecoratedBox(
      key: ValueKey('classical_recording_${recording.recordingKey}'),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                      child: SizedBox.square(
                        dimension: 56,
                        child: MusicCoverArt(
                          semanticLabel:
                              'Cover for ${recording.performerSummary}',
                          coverBuilder: coverBuilder,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.spacingMd),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            recording.performerSummary,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: tokens.cardForeground,
                            ),
                          ),
                          if (metaParts.isNotEmpty) ...[
                            SizedBox(height: tokens.spacingXs),
                            Text(
                              metaParts.join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: tokens.mutedForeground,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: tokens.spacingMd),
                Wrap(
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingSm,
                  children: [
                    FilledButton.icon(
                      key: ValueKey(
                        'classical_recording_play_${recording.recordingKey}',
                      ),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(
                          kMinInteractiveDimension,
                          kMinInteractiveDimension,
                        ),
                      ),
                      icon: const Icon(QuarkIcons.play_arrow),
                      label: const Text('Play whole work'),
                      onPressed: movements.isEmpty ? null : onPlayWork,
                    ),
                    if (onOpenAlbum != null && recording.albumKey.isNotEmpty)
                      OutlinedButton(
                        key: ValueKey(
                          'classical_recording_album_${recording.recordingKey}',
                        ),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(
                            kMinInteractiveDimension,
                            kMinInteractiveDimension,
                          ),
                        ),
                        onPressed: onOpenAlbum,
                        child: const Text('Open album'),
                      ),
                  ],
                ),
                if (onPerformerTap != null && performers.isNotEmpty) ...[
                  SizedBox(height: tokens.spacingSm),
                  Wrap(
                    spacing: tokens.spacingSm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'More from',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.mutedForeground,
                        ),
                      ),
                      for (final name in performers)
                        TextButton(
                          key: ValueKey(
                            'classical_recording_performer_'
                            '${recording.recordingKey}_$name',
                          ),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(
                              kMinInteractiveDimension,
                              kMinInteractiveDimension,
                            ),
                          ),
                          onPressed: () => onPerformerTap!(name),
                          child: Text(name),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (visibleMovements.isNotEmpty) ...[
            Divider(height: 1, color: tokens.border),
            for (var i = 0; i < visibleMovements.length; i++) ...[
              if (i > 0) Divider(height: 1, color: tokens.border),
              ClassicalMovementRow(
                movement: visibleMovements[i],
                index: i + 1,
                showIndex: showNumbers,
                onTap: onMovementTap,
              ),
            ],
          ],
          if (canCollapse) ...[
            Divider(height: 1, color: tokens.border),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: ValueKey(
                  'classical_recording_expand_${recording.recordingKey}',
                ),
                style: TextButton.styleFrom(
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                  padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
                ),
                icon: Icon(
                  expanded ? QuarkIcons.expand_less : QuarkIcons.expand_more,
                ),
                label: Text(
                  expanded
                      ? 'Show fewer movements'
                      : 'Show all ${movements.length} movements',
                ),
                onPressed: onToggleExpanded,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

String _formatTotalDuration(Duration d) {
  final totalMinutes = (d.inSeconds / 60).round();
  if (totalMinutes < 1) return formatMovementDuration(d);
  if (totalMinutes < 60) return '$totalMinutes min';
  final hours = totalMinutes ~/ 60;
  final mins = totalMinutes % 60;
  return mins == 0 ? '$hours hr' : '$hours hr $mins min';
}
