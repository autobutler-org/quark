import 'package:material_ui/material_ui.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A scrolling list of grouped classical works, one [ClassicalWorkTile] each.
///
/// Key prefix: `classical_work_<workKey>` on each row.
class ClassicalWorkList extends StatelessWidget {
  /// Lists [works] in order.
  const ClassicalWorkList({
    required this.works,
    required this.onTap,
    this.showComposer = true,
    super.key,
  });

  /// Grouped works to list.
  final List<MusicWork> works;

  /// Whether to show the composer name in each row's subtitle.
  final bool showComposer;

  /// Called with the canonical `workKey` tapped.
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    if (works.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          EmptyStateWidget(
            icon: QuarkIcons.music_note,
            headline: 'No works grouped yet',
            subtext:
                'Add WORK tags to your audio files to group movements into works.',
          ),
        ],
      );
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: works.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final work = works[i];
        return ClassicalWorkTile(
          item: ClassicalWorkItem(
            workKey: work.workKey,
            title: work.title,
            composer: work.composer,
            catalogNo: work.catalogNo,
            recordingCount: work.recordingCount,
            trackCount: work.trackCount,
          ),
          showComposer: showComposer,
          coverBuilder: MusicCover.builder(work.coverPath, work.coverSerial),
          onTap: onTap,
        );
      },
    );
  }
}
