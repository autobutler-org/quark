import 'package:material_ui/material_ui.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A scrolling list of classical composers, one [ClassicalComposerTile] each.
///
/// Key prefix: `classical_composer_<name>` on each row.
class ClassicalComposerList extends StatelessWidget {
  /// Lists [composers] in order.
  const ClassicalComposerList({
    required this.composers,
    required this.onTap,
    super.key,
  });

  /// Credited composers to list.
  final List<MusicComposer> composers;

  /// Called with the composer name tapped.
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    if (composers.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          EmptyStateWidget(
            icon: QuarkIcons.music_note,
            headline: 'No composers tagged yet',
            subtext:
                'Add COMPOSER tags to your audio files to browse by composer.',
          ),
        ],
      );
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: composers.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final composer = composers[i];
        return ClassicalComposerTile(
          item: ClassicalComposerItem(
            name: composer.name,
            sortName: composer.sortName,
            workCount: composer.workCount,
            recordingCount: composer.recordingCount,
            trackCount: composer.trackCount,
          ),
          coverBuilder: MusicCover.builder(
            composer.coverPath,
            composer.coverSerial,
          ),
          onTap: onTap,
        );
      },
    );
  }
}
