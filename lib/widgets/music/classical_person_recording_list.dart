import 'package:material_ui/material_ui.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A scrolling list of the recordings one musician conducted or performed
/// on (#2995), one [ClassicalPersonRecordingTile] each, with the part they
/// played beside it.
///
/// Key prefix: `classical_person_recording_<role>_<recordingKey>` on each
/// row.
class ClassicalPersonRecordingList extends StatelessWidget {
  /// Lists [recordings] in order.
  const ClassicalPersonRecordingList({
    required this.recordings,
    required this.onTap,
    super.key,
  });

  /// The recordings to list.
  final List<MusicPersonRecording> recordings;

  /// Called with the recording tapped.
  final ValueChanged<MusicPersonRecording> onTap;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: recordings.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final recording = recordings[i];
        return ClassicalPersonRecordingTile(
          item: ClassicalPersonRecordingItem(
            recordingKey: recording.recordingKey,
            role: recording.role,
            instrument: recording.instrument,
            workKey: recording.workKey,
            workTitle: recording.workTitle,
            composer: recording.composer,
            albumKey: recording.albumKey,
            albumTitle: recording.albumTitle,
            year: recording.year,
          ),
          coverBuilder: MusicCover.builder(
            recording.coverPath,
            recording.coverSerial,
          ),
          onTap: (_) => onTap(recording),
        );
      },
    );
  }
}
