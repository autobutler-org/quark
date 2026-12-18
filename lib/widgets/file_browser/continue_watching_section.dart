import 'package:material_ui/material_ui.dart';
import 'package:quark/models/in_progress_video.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The "Continue watching" row at the top of Files (#2985): the signed-in
/// user's started, unwatched videos as package `ContinueWatchingRow` cards.
///
/// It fetches the list itself and shows nothing while loading, on an error, or
/// when the list is empty, so a user who has not started a video never sees
/// it. Tapping a card calls [onOpen]; the page opens the item, which resumes
/// where it stopped.
///
/// Changing [refreshToken] fetches the list again in place, keeping the last
/// list on screen until the new one arrives, as the Recently uploaded strip
/// does (#2446).
class ContinueWatchingSection extends StatefulWidget {
  const ContinueWatchingSection({
    required this.onOpen,
    this.refreshToken = 0,
    this.listInProgress = PlaybackPositionService.listInProgress,
    this.title = 'Continue watching',
    this.icon = QuarkIcons.play_arrow,
    this.keyPrefix = 'continue_watching',
    super.key,
  });

  /// Opens the tapped item.
  final ValueChanged<InProgressVideo> onOpen;

  /// Bump to refetch the list without remounting the row.
  final int refreshToken;

  /// Fetches the items; injectable for tests.
  final Future<List<InProgressVideo>> Function({int limit}) listInProgress;

  /// Heading over the strip.
  final String title;

  /// Glyph beside [title] and on each card.
  final IconData icon;

  /// Prefix for the row and card keys.
  final String keyPrefix;

  @override
  State<ContinueWatchingSection> createState() =>
      _ContinueWatchingSectionState();
}

class _ContinueWatchingSectionState extends State<ContinueWatchingSection> {
  late Future<List<InProgressVideo>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.listInProgress(limit: 20);
  }

  @override
  void didUpdateWidget(ContinueWatchingSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshToken != oldWidget.refreshToken) {
      _future = widget.listInProgress(limit: 20);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<InProgressVideo>>(
      future: _future,
      builder: (context, snapshot) {
        // A resume list is never worth an error on the Files page.
        if (snapshot.hasError || !snapshot.hasData) {
          return const SizedBox.shrink();
        }
        // A card's id is its path, prefixed by the device when it is not the
        // internal drive, so its Probe key names the item.
        final byId = {
          for (final video in snapshot.data!)
            if (video.deviceSerial.isEmpty)
              video.relPath: video
            else
              '${video.deviceSerial}:${video.relPath}': video,
        };
        return ContinueWatchingRow(
          title: widget.title,
          icon: widget.icon,
          keyPrefix: widget.keyPrefix,
          items: [
            for (final MapEntry(key: id, value: video) in byId.entries)
              ContinueWatchingItem(
                id: id,
                title: video.name,
                subtitle: video.folder,
                position: video.state.position,
                duration: video.state.duration,
              ),
          ],
          onOpen: (item) => widget.onOpen(byId[item.id]!),
        );
      },
    );
  }
}
