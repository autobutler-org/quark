import 'package:material_ui/material_ui.dart';
import 'package:quark/models/in_progress_video.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/widgets/file_browser/continue_watching_section.dart';
import 'package:quark_icons/quark_icons.dart';

/// The "Continue listening" row at the top of Files (#4932): the signed-in
/// user's started, unfinished audiobooks and long audio, listed apart from
/// videos' [ContinueWatchingSection].
///
/// Shows nothing while loading, on an error, or when nothing is in progress.
/// Tapping a card calls [onOpen] to resume playback where it stopped.
class ContinueListeningSection extends StatelessWidget {
  /// Shows started audiobooks and long audio; [listInProgress] is injectable
  /// for tests.
  const ContinueListeningSection({
    required this.onOpen,
    this.refreshToken = 0,
    this.listInProgress = PlaybackPositionService.listInProgressAudio,
    super.key,
  });

  /// Opens the tapped audiobook or audio item.
  final ValueChanged<InProgressVideo> onOpen;

  /// Bump to refetch the list without remounting the row.
  final int refreshToken;

  /// Fetches the started audio items; injectable for tests.
  final Future<List<InProgressVideo>> Function({int limit}) listInProgress;

  @override
  Widget build(BuildContext context) => ContinueWatchingSection(
    title: 'Continue listening',
    icon: QuarkIcons.headphones,
    keyPrefix: 'continue_listening',
    refreshToken: refreshToken,
    listInProgress: listInProgress,
    onOpen: onOpen,
  );
}
