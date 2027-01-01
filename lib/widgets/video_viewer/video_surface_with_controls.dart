import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:quark/controllers/subtitle_controller.dart';
import 'package:quark/controllers/up_next_controller.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/image_viewer/shortcut_row.dart';
import 'package:quark/widgets/image_viewer/viewer_backdrop.dart';
import 'package:quark/widgets/image_viewer/viewer_chrome.dart';
import 'package:quark/widgets/layout/pull_to_dismiss.dart';
import 'package:quark/widgets/video_viewer/chapter_sheet.dart';
import 'package:quark/widgets/video_viewer/player_controls.dart';
import 'package:quark/widgets/video_viewer/subtitle_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        QuarkDisplayFeatures,
        SubtitleOverlay,
        UpNextCard,
        VideoCropAspect,
        VideoCropOverlay,
        VideoCropRect,
        VideoEditedFrame,
        VideoPlaybackEdits;
import 'package:video_player/video_player.dart';

/// The video itself plus its overlaid controls, which fade out while playing
/// and come back on a tap, and the subtitles of [subtitles] over the picture,
/// lifted above the controls while they show. The [chapters] are marked on
/// the seek bar and listed from its Chapters button, and in the last seconds
/// of an episode [upNext]'s card counts down to the next one.
///
/// Given [onSwipeDown], a swipe down on the picture pulls it after the finger
/// and closes, as a photo does, while the controls and the black fade
/// (#5729). The controls lie over the picture, so a drag on the seek bar or a
/// button is never a pull.
///
/// Keyboard: Space plays and pauses, ← and → skip back and forward ten
/// seconds, and ? lists those shortcuts.
class VideoSurfaceWithControls extends StatefulWidget {
  final VideoPlayerController controller;
  final bool isFullscreen;
  final VoidCallback onToggleFullscreen;
  final Widget? topOverlay;

  /// The key of the `RepaintBoundary` around the video alone, without the
  /// controls, which Save frame captures.
  final GlobalKey? frameKey;
  // Trim state passed down from the video viewer page.
  final bool trimMode;
  final double trimStart;
  final double trimEnd;
  final ValueChanged<double>? onTrimStartChanged;
  final ValueChanged<double>? onTrimEndChanged;

  /// The video's subtitles. Null shows none and leaves the subtitle button
  /// out.
  final SubtitleController? subtitles;

  /// The video's chapters. Null marks none and leaves the chapters button
  /// out.
  final VideoChaptersController? chapters;

  /// What plays after this episode. Null, or a null [onPlayNext], shows no
  /// up-next card.
  final UpNextController? upNext;

  /// Plays [upNext]'s episode now, from the card's Play now.
  final VoidCallback? onPlayNext;

  /// Non-destructive playback edits (crop, flip, color, or unbaked rotation)
  /// applied over the video picture (#4210).
  final VideoPlaybackEdits edits;

  /// When true, bypasses [edits] so the user can compare with the original.
  final bool showOriginal;

  /// When true, shows the full oriented frame with [VideoCropOverlay] on top
  /// so the user can drag crop handles without toggling playback controls.
  final bool cropMode;

  /// Active aspect preset while [cropMode] is true.
  final VideoCropAspect cropAspect;

  /// Called when the user drags the crop rectangle in [cropMode].
  final ValueChanged<VideoCropRect>? onCropChanged;

  /// Called when a swipe down on the picture asks to close it, or to leave
  /// full screen; null turns the gesture off, as [cropMode] does.
  final VoidCallback? onSwipeDown;

  /// Told how far the picture has been pulled, for the page around it to fade
  /// with; null when nothing outside this widget does.
  final ValueNotifier<PhotoPull>? pull;

  /// Passed to [PlayerControls.onSmallWindow].
  final VoidCallback? onSmallWindow;

  const VideoSurfaceWithControls({
    super.key,
    required this.controller,
    required this.isFullscreen,
    required this.onToggleFullscreen,
    this.topOverlay,
    this.frameKey,
    this.trimMode = false,
    this.trimStart = 0.0,
    this.trimEnd = 1.0,
    this.onTrimStartChanged,
    this.onTrimEndChanged,
    this.subtitles,
    this.chapters,
    this.upNext,
    this.onPlayNext,
    this.edits = VideoPlaybackEdits.none,
    this.showOriginal = false,
    this.cropMode = false,
    this.cropAspect = VideoCropAspect.free,
    this.onCropChanged,
    this.onSwipeDown,
    this.pull,
    this.onSmallWindow,
  });

  @override
  State<VideoSurfaceWithControls> createState() =>
      _VideoSurfaceWithControlsState();
}

class _VideoSurfaceWithControlsState extends State<VideoSurfaceWithControls> {
  static const Duration _hideDelay = Duration(seconds: 3);
  static const Duration _skip = Duration(seconds: 10);
  // About the height of the controls strip, which subtitles clear while it
  // shows.
  static const double _controlsHeight = 88;
  final FocusNode _focusNode = FocusNode(debugLabel: 'VideoSurface');
  final _ownPull = ValueNotifier<PhotoPull>(photoAtRest);
  Timer? _hideTimer;
  bool _controlsVisible = true;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handlePlayerStateChanged);
    _scheduleHideIfPlaying();
  }

  @override
  void didUpdateWidget(covariant VideoSurfaceWithControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handlePlayerStateChanged);
      widget.controller.addListener(_handlePlayerStateChanged);
      _scheduleHideIfPlaying();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handlePlayerStateChanged);
    _cancelHideTimer();
    _focusNode.dispose();
    _ownPull.dispose();
    super.dispose();
  }

  void _handlePlayerStateChanged() {
    if (!mounted) {
      return;
    }
    if (widget.controller.value.isPlaying) {
      _scheduleHideIfPlaying();
      return;
    }

    _cancelHideTimer();
    if (!_controlsVisible) {
      setState(() {
        _controlsVisible = true;
      });
    }
  }

  void _cancelHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = null;
  }

  void _scheduleHideIfPlaying() {
    _cancelHideTimer();
    if (!widget.controller.value.isPlaying) {
      return;
    }
    _hideTimer = Timer(_hideDelay, () {
      if (!mounted || !widget.controller.value.isPlaying) {
        return;
      }
      setState(() {
        _controlsVisible = false;
      });
    });
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    // "?" arrives as the question key, or as slash with the character "?"
    // (US Shift+/).
    if (event.logicalKey == LogicalKeyboardKey.question ||
        event.character == '?') {
      // A held ? would otherwise stack the dialog.
      if (event is KeyDownEvent) _showShortcuts();
      _onControlsInteraction();
      return KeyEventResult.handled;
    }
    final controller = widget.controller;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.space:
        // A held Space would otherwise flicker between play and pause.
        if (event is KeyRepeatEvent) return KeyEventResult.handled;
        controller.value.isPlaying ? controller.pause() : controller.play();
      case LogicalKeyboardKey.arrowLeft:
        controller.seekTo(controller.value.position - _skip);
      case LogicalKeyboardKey.arrowRight:
        controller.seekTo(controller.value.position + _skip);
      default:
        return KeyEventResult.ignored;
    }
    _onControlsInteraction();
    return KeyEventResult.handled;
  }

  /// The same short list the image viewer opens on ?, for the keys this
  /// surface actually handles.
  void _showShortcuts() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('video_shortcuts_dialog'),
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          'Keyboard shortcuts',
          style: TextStyle(color: Colors.white),
        ),
        content: const SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ShortcutRow(shortcut: 'Space', description: 'Play / Pause'),
              ShortcutRow(shortcut: '←', description: 'Back 10 seconds'),
              ShortcutRow(shortcut: '→', description: 'Forward 10 seconds'),
              ShortcutRow(shortcut: '?', description: 'Show this help'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close', style: TextStyle(color: Colors.white70)),
          ),
        ],
      ),
    );
  }

  void _onSurfaceTap() {
    _focusNode.requestFocus();
    setState(() {
      _controlsVisible = !_controlsVisible;
    });
    if (_controlsVisible) {
      _scheduleHideIfPlaying();
    } else {
      _cancelHideTimer();
    }
  }

  void _onControlsInteraction() {
    if (!_controlsVisible) {
      setState(() {
        _controlsVisible = true;
      });
    }
    _scheduleHideIfPlaying();
  }

  double _safeAspectRatio(double raw) {
    if (!raw.isFinite || raw <= 0) {
      return 16 / 9;
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final ratio = _safeAspectRatio(widget.controller.value.aspectRatio);
    final quarterTurns = (((widget.edits.rotation % 360) + 360) % 360) ~/ 90;
    final orientedRatio = quarterTurns.isOdd ? 1 / ratio : ratio;
    final subtitles = widget.subtitles;
    final chapters = widget.chapters;
    final upNext = widget.upNext;
    final onPlayNext = widget.onPlayNext;
    final pull = widget.pull ?? _ownPull;
    final cropping = widget.cropMode && widget.onCropChanged != null;

    Widget buildVideoPicture({
      required double subtitleBottomInset,
      double? maxStartPaneWidth,
    }) {
      final frame = Center(
        child: VideoEditedFrame(
          aspectRatio: ratio,
          edits: widget.edits,
          showOriginal: widget.showOriginal,
          applyCrop: !cropping,
          overlay: Stack(
            fit: StackFit.expand,
            children: [
              // Outside the frame key, so Save frame keeps the picture
              // alone.
              if (subtitles != null)
                ListenableBuilder(
                  listenable: subtitles,
                  builder: (context, _) =>
                      ValueListenableBuilder<VideoPlayerValue>(
                        valueListenable: widget.controller,
                        builder: (context, value, _) => SubtitleOverlay(
                          cues: subtitles.cues,
                          position: value.position,
                          appearance: subtitles.appearance,
                          bottomInset: subtitleBottomInset,
                        ),
                      ),
                ),
              if (cropping && !widget.showOriginal)
                VideoCropOverlay(
                  crop: widget.edits.crop,
                  sourceAspectRatio: orientedRatio,
                  aspect: widget.cropAspect,
                  onChanged: widget.onCropChanged!,
                ),
            ],
          ),
          child: RepaintBoundary(
            key: widget.frameKey,
            child: VideoPlayer(widget.controller),
          ),
        ),
      );
      return PullToDismiss(
        onSwipeDown: cropping ? null : widget.onSwipeDown,
        pull: pull,
        child: Stack(
          children: [
            if (maxStartPaneWidth == null)
              frame
            else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox(width: maxStartPaneWidth, child: frame),
              ),
            if (!cropping)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _onSurfaceTap,
                  child: const SizedBox.expand(),
                ),
              ),
          ],
        ),
      );
    }

    final controlsChrome = ViewerChrome(
      hidden: !_controlsVisible,
      pull: pull,
      child: ListenableBuilder(
        listenable: Listenable.merge([?subtitles, ?chapters]),
        builder: (context, _) => PlayerControls(
          controller: widget.controller,
          onSubtitles: subtitles == null
              ? null
              : () => showSubtitleSheet(context, subtitles),
          subtitlesOn: subtitles?.selected != null,
          chapters: chapters?.chapters ?? const [],
          onChapters: chapters == null || chapters.chapters.isEmpty
              ? null
              : () => showChapterSheet(
                  context,
                  chapters,
                  player: widget.controller,
                  position: () => widget.controller.value.position,
                  onSeek: widget.controller.seekTo,
                ),
          onSmallWindow: widget.onSmallWindow,
          isFullscreen: widget.isFullscreen,
          onToggleFullscreen: () {
            _onControlsInteraction();
            widget.onToggleFullscreen();
          },
          onInteraction: _onControlsInteraction,
          trimMode: widget.trimMode,
          trimStart: widget.trimStart,
          trimEnd: widget.trimEnd,
          onTrimStartChanged: widget.onTrimStartChanged,
          onTrimEndChanged: widget.onTrimEndChanged,
        ),
      ),
    );

    final upNextOverlay = upNext == null || onPlayNext == null
        ? null
        : ListenableBuilder(
            listenable: Listenable.merge([upNext, widget.controller]),
            builder: (context, _) {
              final value = widget.controller.value;
              final left = upNext.countdownLeft(value.position, value.duration);
              final next = upNext.next;
              if (left == null || next == null) {
                return const SizedBox.shrink();
              }
              return Positioned(
                left: 16,
                right: 16,
                bottom: 16 + (_controlsVisible ? _controlsHeight : 0),
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: ViewerChrome(
                    hidden: false,
                    pull: pull,
                    child: UpNextCard(
                      key: const ValueKey('video_up_next_card'),
                      title: next.heading,
                      subtitle: next.title,
                      remaining: left,
                      countdown: UpNextController.countdown,
                      onPlayNow: onPlayNext,
                      onCancel: upNext.cancel,
                    ),
                  ),
                ),
              );
            },
          );

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final features = QuarkDisplayFeatures.of(context);
          final tabletop = cropping
              ? null
              : features.tabletopSplitFor(
                  bodyHeight: constraints.maxHeight,
                  bottomInset: MediaQuery.viewInsetsOf(context).bottom,
                );
          if (tabletop != null &&
              tabletop.topHeight > 0 &&
              tabletop.bottomHeight > 0) {
            return Stack(
              children: [
                Positioned.fill(child: ViewerBackdrop(pull: pull)),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: tabletop.topHeight,
                      child: QuarkDisplayFeatures.scopeToSubScreen(
                        context,
                        tabletop.topSubScreen,
                        child: Stack(
                          children: [
                            buildVideoPicture(subtitleBottomInset: 0),
                            if (widget.topOverlay case final topOverlay?)
                              ViewerChrome(
                                hidden: !_controlsVisible,
                                pull: pull,
                                child: topOverlay,
                              ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(height: tabletop.seamHeight),
                    Expanded(
                      child: QuarkDisplayFeatures.scopeToSubScreen(
                        context,
                        tabletop.bottomSubScreen,
                        child: Stack(
                          alignment: Alignment.bottomCenter,
                          children: [
                            Positioned.fill(
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onTap: _onSurfaceTap,
                                child: const SizedBox.expand(),
                              ),
                            ),
                            controlsChrome,
                            ?upNextOverlay,
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            );
          }

          final avoidVerticalPicture =
              !cropping &&
              (features.isBookPosture ||
                  (features.verticalHingeBounds?.width ?? 0) > 0);
          final verticalSplit = avoidVerticalPicture
              ? features.splitFor(
                  direction: Directionality.of(context),
                  minSeamWidth: 0,
                )
              : null;

          return Stack(
            alignment: Alignment.bottomCenter,
            children: [
              Positioned.fill(child: ViewerBackdrop(pull: pull)),
              buildVideoPicture(
                subtitleBottomInset: _controlsVisible ? _controlsHeight : 0,
                maxStartPaneWidth: verticalSplit?.paneWidth,
              ),
              if (widget.topOverlay case final topOverlay?)
                ViewerChrome(
                  hidden: !_controlsVisible,
                  pull: pull,
                  child: topOverlay,
                ),
              controlsChrome,
              ?upNextOverlay,
            ],
          );
        },
      ),
    );
  }
}
