import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark/widgets/layout/chat_room_bar.dart';
import 'package:quark/widgets/layout/chat_voice_bar.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark/widgets/layout/tooltip_headroom.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Puts the [MusicMiniPlayer] bar under every page while [player] has a
/// track (#4764). It sits above the router, in the app's builder, so the
/// bar and the music outlive whatever page is open.
///
/// The bar stays out of the way of the full player, which already shows
/// everything it would, and of the on-screen keyboard. While it shows, the
/// page above it is told the bottom safe area is taken, since the bar keeps
/// clear of it itself. Tapping the bar calls [onOpen] with the track, for
/// the app to open the full player on it.
///
/// While [voice] is on a chat voice message (#5838) the bar is a
/// [ChatVoiceBar] instead, until the music plays again. Tapping that calls
/// [onOpenVoice] with the message.
///
/// While this device is in a voice room (#5939) a [ChatRoomBar] sits above
/// that bar, or alone. Tapping it calls [onOpenRoom] with the channel's id.
class MusicPlayerBarHost extends StatelessWidget {
  /// Shows [child] with [player]'s bar, or [voice]'s, under it.
  const MusicPlayerBarHost({
    required this.player,
    required this.onOpen,
    required this.voice,
    required this.onOpenVoice,
    required this.rooms,
    required this.onOpenRoom,
    required this.onChooseMicrophone,
    required this.video,
    required this.child,
    super.key,
  });

  /// The app's player.
  final MusicPlayerController player;

  /// Opens the full player on a track.
  final ValueChanged<MusicTrack> onOpen;

  /// The app's voice message player.
  final ChatVoicePlayerController voice;

  /// Goes to a voice message in its channel.
  final ValueChanged<ChatVoiceTrack> onOpenVoice;

  /// The app's voice rooms.
  final ChatRoomController rooms;

  /// Goes to the channel of the voice room this device is in.
  final ValueChanged<int> onOpenRoom;

  /// Shows the microphones the voice room can use.
  final VoidCallback onChooseMicrophone;

  /// The app's video, whose small window [child] shows (#5840).
  final VideoWindowController video;

  /// The app's pages.
  final Widget child;

  /// The room for a tooltip over the bars, enough for one of three lines.
  static const double _tooltipRoom = 96;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([player, voice, rooms]),
    builder: (context, _) {
      final media = MediaQuery.of(context);
      final track = player.track;
      final book = player.audiobook;
      final message = voice.playing || voice.loading || !player.isPlaying
          ? voice.track
          : null;
      final bar = message != null
          ? ChatVoiceBar(
              key: const ValueKey('chat_voice_bar'),
              player: voice,
              track: message,
              onOpen: onOpenVoice,
            )
          : track != null && !player.isViewOpen
          ? MusicMiniPlayer(
              key: const ValueKey('music_player_bar'),
              title: book != null && book.title.isNotEmpty
                  ? book.title
                  : track.title,
              subtitle: book != null && book.authorLine.isNotEmpty
                  ? book.authorLine
                  : track.artist,
              isPlaying: player.isPlaying,
              isLoading: player.loading,
              error: player.error,
              progress: player.progress,
              coverBuilder: book != null
                  ? (book.hasCover
                        ? (_) => BookCoverImage(
                            path: book.relPath,
                            serial: book.deviceSerial,
                            version: book.coverVersion,
                          )
                        : null)
                  : track.hasCover
                  ? MusicCover.builder(track.relPath, track.serial)
                  : null,
              onPlayPause: player.togglePlay,
              onNext: player.queue.hasNext ? player.next : null,
              onOpen: () => onOpen(track),
              onClose: player.close,
            )
          : null;
      final roomBar = switch (rooms.phase) {
        ChatRoomPhase.inside || ChatRoomPhase.reconnecting => ChatRoomBar(
          key: const ValueKey('chat_room_bar'),
          rooms: rooms,
          onOpen: onOpenRoom,
          onChooseMicrophone: onChooseMicrophone,
        ),
        ChatRoomPhase.out || ChatRoomPhase.joining => null,
      };
      final visible =
          (bar != null || roomBar != null) && media.viewInsets.bottom == 0;
      // The same widgets whether or not the bar shows, so the pages keep
      // their state as it comes and goes.
      return Column(
        children: [
          Expanded(
            child: MediaQuery(
              data: visible ? media.removePadding(removeBottom: true) : media,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                includeSemantics: false,
                onKeyEvent: (pages, _) {
                  _letTabLeave(pages, visible || video.windowed != null);
                  return KeyEventResult.ignored;
                },
                child: child,
              ),
            ),
          ),
          if (visible)
            // Above the router there is no overlay for the tooltips. This one
            // reaches up over the page, or they'd have no room and show below
            // the bottom of the screen.
            TooltipHeadroom(
              height: _tooltipRoom,
              child: Overlay.wrap(
                alwaysSizeToContent: true,
                clipBehavior: Clip.none,
                child: Padding(
                  padding: const EdgeInsets.only(top: _tooltipRoom),
                  child: TooltipTheme(
                    data: TooltipTheme.of(context).copyWith(preferBelow: false),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (roomBar != null)
                          MediaQuery.removePadding(
                            key: const ValueKey('chat_room_bar_slot'),
                            context: context,
                            // The bar under it keeps clear of the bottom edge.
                            removeBottom: bar != null,
                            child: roomBar,
                          ),
                        ?bar,
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  /// Lets Tab go on from the last control of the page to the bar, or a video's
  /// small window, while one is [visible]. The navigator under [pages]
  /// otherwise keeps focus to itself, and has no setting for it.
  static void _letTabLeave(FocusNode pages, bool visible) {
    final navigator = FocusManager.instance.primaryFocus?.ancestors
        .takeWhile((node) => node != pages)
        .whereType<FocusScopeNode>()
        .lastOrNull;
    navigator?.traversalEdgeBehavior = visible
        ? TraversalEdgeBehavior.parentScope
        : TraversalEdgeBehavior.closedLoop;
  }
}
