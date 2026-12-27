import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/hdr_copy.dart';
import 'package:quark/widgets/image_viewer/photo_page_scroll_physics.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/image_viewer/single_finger_vertical_drag.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The swipeable photo surface, with the Live Photo badge, the buttons and
/// the press-and-hold that play a photo's paired clip, and the gestures that
/// open and close the mobile drawer and close the viewer.
///
/// A photo with a clip shows [PhotoClipControls] in its bottom left corner:
/// play or stop, and mute or unmute (#3571). Press-and-hold plays the clip
/// for as long as the finger is down.
///
/// An HDR photo carries an HDR badge at the top right; given [onToggleHdr]
/// it switches the photo between HDR and SDR (#4193).
///
/// A Live Photo plays on a press and hold, or while a mouse rests on its
/// LIVE badge, and stops when either ends (#4158).
///
/// A swipe sideways turns the page. A swipe down pulls the photo after the
/// finger, shrinking it a little, and closes the viewer through [onSwipeDown]
/// once it has gone far or fast enough (#3358); let go before that, or flicked
/// back up, it springs home. [pull] reports how far it has gone, for the bars
/// and the backdrop to fade with (#5723). With the info drawer open the same
/// swipe closes that instead, through [onDismissInfo], and a swipe up opens it
/// through [onSwipeUp]. Zoomed in, the caller passes none of the swipes and
/// [zoomedIn], and every drag pans the photo instead (#1707).
///
/// Only a transform changes while the finger moves; the pages are not rebuilt.
/// Under reduced motion the photo still follows the finger, but does not
/// shrink, spring or slide away.
///
/// A panorama or a 360 photo carries a [PanoramaBadge] in the top right
/// corner, under the HDR badge when the photo has both, with the View flat
/// toggle that switches between looking around and the plain image (#4192).
/// While it is looked around in, the caller passes [zoomedIn] too, so the
/// drags go to the panorama or the sphere.
class PhotoArea extends StatefulWidget {
  /// The photo for [currentIndex].
  final Widget currentPhoto;

  /// The photo at any other index, when it is at hand to show while a swipe
  /// drags it in; null shows a black page, and a spinner while [loading].
  final Widget? Function(int index)? neighborPhoto;
  final PageController pageController;
  final int currentIndex;

  /// How many pages the view holds, loaded or not.
  final int imageCount;
  final ValueChanged<int> onPageChanged;
  final bool zoomedIn;
  final bool loading;
  final bool isLive;

  /// Whether the Live Photo's motion has loaded and can play.
  final bool liveVideoReady;

  /// Why the motion cannot play, shown as the badge's tooltip; null while it
  /// loads and once it can.
  final String? liveUnavailableMessage;

  /// Why an embedded motion video will not play, shown under the badge.
  /// Null when it can or is still loading.
  final String? liveVideoError;

  /// Whether the motion is playing over the still.
  final bool liveVideoPlaying;

  /// Whether the clip's sound is off.
  final bool liveVideoMuted;

  /// Called to play the motion once: a press and hold on the photo, or a
  /// mouse coming onto the LIVE badge.
  final VoidCallback onStartLivePlayback;

  /// Called to end it early: the finger lifting, or the mouse leaving.
  final VoidCallback onStopLivePlayback;

  /// Mutes the clip, or unmutes it while [liveVideoMuted].
  final VoidCallback onToggleLiveMute;

  /// Whether the photo on screen carries an HDR gain map.
  final bool isHdr;

  /// Whether the photo shows in HDR now.
  final bool hdrOn;

  /// Called to switch between HDR and SDR; null where this screen can only
  /// show the photo in SDR.
  final VoidCallback? onToggleHdr;

  /// Called on a single tap; null does nothing.
  final VoidCallback? onTap;

  /// Called when a swipe down asks to close the open info drawer. While this
  /// is set the swipe is the drawer's, and [onSwipeDown] waits its turn.
  final VoidCallback? onDismissInfo;

  /// Called when a swipe up asks for the photo's info; null turns it off.
  final VoidCallback? onSwipeUp;

  /// Called when a swipe down asks to close the viewer; null turns the
  /// gesture off. Only one finger pulls: a second hands the gesture to the
  /// zoom's pinch. A mouse never drags it: on a desktop the photo is not
  /// something the pointer pulls around.
  final VoidCallback? onSwipeDown;

  /// Told how far the photo has been pulled down; null when nothing fades
  /// with it.
  final ValueNotifier<PhotoPull>? pull;

  /// Whether the photo is a panorama or a 360 photo, which draws the badge;
  /// null for a flat photo.
  final PanoramaKind? panoramaKind;

  /// Whether a panorama or a 360 photo is being shown flat.
  final bool viewFlat;

  /// Called with the flat state the badge's toggle asks for.
  final ValueChanged<bool>? onViewFlatChanged;

  /// Whether moving the phone to look around is currently active (#4506).
  final bool motionLook;

  /// Called when the user toggles phone motion look; null hides the control.
  final ValueChanged<bool>? onMotionLookChanged;

  const PhotoArea({
    super.key,
    required this.currentPhoto,
    this.neighborPhoto,
    required this.pageController,
    required this.currentIndex,
    required this.imageCount,
    required this.onPageChanged,
    required this.zoomedIn,
    required this.loading,
    required this.isLive,
    required this.liveVideoReady,
    this.liveUnavailableMessage,
    this.liveVideoError,
    required this.liveVideoPlaying,
    required this.liveVideoMuted,
    required this.onStartLivePlayback,
    required this.onStopLivePlayback,
    required this.onToggleLiveMute,
    this.isHdr = false,
    this.hdrOn = false,
    this.onToggleHdr,
    this.onTap,
    this.onDismissInfo,
    this.onSwipeUp,
    this.onSwipeDown,
    this.pull,
    this.panoramaKind,
    this.viewFlat = false,
    this.onViewFlatChanged,
    this.motionLook = false,
    this.onMotionLookChanged,
  });

  @override
  State<PhotoArea> createState() => _PhotoAreaState();
}

class _PhotoAreaState extends State<PhotoArea>
    with SingleTickerProviderStateMixin {
  /// Where the photo is, from its place at rest.
  final _offset = ValueNotifier<Offset>(Offset.zero);

  /// Where the finger took hold: the photo shrinks around it, so it never
  /// slides out from under the finger.
  Offset _grip = Offset.zero;

  /// Where the finger, and the photo, were when the drag began.
  Offset _dragStart = Offset.zero;
  Offset _offsetAtStart = Offset.zero;

  /// Set when the system took the touch away, which is not a finger lifting.
  bool _interrupted = false;

  /// Runs the photo home (1 to 0) or away (0 to 1).
  late final _motion = AnimationController.unbounded(vsync: this)
    ..addListener(_onMotion);
  Offset _motionFrom = Offset.zero;
  Offset _leaveBy = Offset.zero;
  bool _leaving = false;

  @override
  void dispose() {
    _motion.dispose();
    _offset.dispose();
    super.dispose();
  }

  void _moveTo(Offset offset, {double leaving = 0}) {
    _offset.value = offset;
    widget.pull?.value = (down: _downOf(offset), leaving: leaving);
  }

  static double _downOf(Offset offset) =>
      (offset.dy / ImageViewerConfig.dismissFadeDistance).clamp(0.0, 1.0);

  void _onMotion() {
    final t = _motion.value;
    _leaving
        ? _moveTo(_motionFrom + _leaveBy * t, leaving: t.clamp(0.0, 1.0))
        : _moveTo(_motionFrom * t);
  }

  void _onDragStart(DragStartDetails details) {
    // Caught on its way home, the photo carries on from where it is.
    if (_leaving) return;
    _motion.stop();
    _interrupted = false;
    _dragStart = details.globalPosition;
    _offsetAtStart = _offset.value;
    if (_offsetAtStart == Offset.zero) _grip = details.localPosition;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_leaving) return;
    final by = _offsetAtStart + details.globalPosition - _dragStart;
    if (by.dy <= 0) {
      _moveTo(
        widget.onSwipeUp == null
            ? Offset.zero
            : Offset(0, by.dy * ImageViewerConfig.swipeUpFollow),
      );
      return;
    }
    if (widget.onDismissInfo != null || widget.onSwipeDown == null) return;
    // Sideways movement comes in over the first stretch, so a photo pulled
    // back up through its place does not jump across.
    final sideways = (by.dy / ImageViewerConfig.dismissDragDistance).clamp(
      0.0,
      1.0,
    );
    _moveTo(Offset(by.dx * sideways, by.dy));
  }

  void _onDragEnd(DragEndDetails details) {
    if (_leaving) return;
    final moved = _offsetAtStart.dy + details.globalPosition.dy - _dragStart.dy;
    final velocity = details.primaryVelocity ?? 0;
    if (_interrupted) {
      _springHome(0);
    } else if (_asksFor(
      moved,
      velocity,
      widget.onDismissInfo == null
          ? ImageViewerConfig.dismissDragDistance
          : ImageViewerConfig.infoDragDistance,
    )) {
      final onDismissInfo = widget.onDismissInfo;
      if (onDismissInfo != null) {
        onDismissInfo();
        _springHome(0);
      } else if (widget.onSwipeDown case final onSwipeDown?) {
        _leave(onSwipeDown, velocity);
      }
    } else {
      if (_asksFor(-moved, -velocity, ImageViewerConfig.infoDragDistance)) {
        widget.onSwipeUp?.call();
      }
      _springHome(velocity);
    }
  }

  /// Whether a drag that ended [moved] along its way, at [velocity] along it,
  /// means it: far enough with the finger at rest, or a flick. One that was
  /// already heading back does not.
  bool _asksFor(double moved, double velocity, double distance) =>
      (moved >= distance &&
          velocity > -ImageViewerConfig.dismissCancelVelocity) ||
      (moved >= ImageViewerConfig.flingMinDistance &&
          velocity >= ImageViewerConfig.dismissFlingVelocity);

  /// Brings the photo back to its place, starting at the finger's [velocity].
  void _springHome(double velocity) {
    _leaving = false;
    _motionFrom = _offset.value;
    if (_motionFrom.dy.abs() < 1 || reduceMotionOf(context)) {
      _motion.stop();
      _moveTo(Offset.zero);
      return;
    }
    // At most as fast as covers the distance in a twentieth of a second, so a
    // hard flick from close to home does not throw the photo past it.
    _motion.animateWith(
      SpringSimulation(
        SpringDescription.withDampingRatio(
          mass: 1,
          stiffness: ImageViewerConfig.springBackStiffness,
        ),
        1,
        0,
        (velocity / _motionFrom.dy).clamp(-20.0, 20.0),
        snapToEnd: true,
      ),
    );
  }

  /// Asks to close with the photo where the finger left it, and lets it slide
  /// on and fade out while the route's own transition runs over the top.
  void _leave(VoidCallback close, double velocity) {
    final reduce = reduceMotionOf(context);
    _leaving = true;
    _motionFrom = _offset.value;
    final seconds =
        ImageViewerConfig.dismissLeaveDuration.inMicroseconds /
        Duration.microsecondsPerSecond;
    _leaveBy = reduce
        ? Offset.zero
        : Offset(
            0,
            math.max(
              ImageViewerConfig.dismissLeaveDistance,
              velocity * seconds,
            ),
          );
    _motion.value = 0;
    _motion
        .animateTo(
          1,
          duration: ImageViewerConfig.dismissLeaveDuration,
          curve: Curves.easeOut,
        )
        .whenComplete(() {
          // Still the page on top: whoever was asked did not close it, so the
          // photo comes back rather than leave an empty screen.
          if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
            _springHome(0);
          }
        });
    close();
  }

  @override
  Widget build(BuildContext context) {
    final swipes =
        widget.onSwipeDown != null ||
        widget.onSwipeUp != null ||
        widget.onDismissInfo != null;
    final reduce = reduceMotionOf(context);
    final canPlayLive = widget.isLive && widget.liveVideoReady;
    final panoramaKind = widget.panoramaKind;
    final detector = RawGestureDetector(
      gestures: {
        if (swipes)
          SingleFingerVerticalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                SingleFingerVerticalDragGestureRecognizer
              >(
                // Only a finger or a pen pulls the photo.
                () => SingleFingerVerticalDragGestureRecognizer(
                  debugOwner: this,
                  supportedDevices: const {
                    PointerDeviceKind.touch,
                    PointerDeviceKind.stylus,
                    PointerDeviceKind.invertedStylus,
                    PointerDeviceKind.unknown,
                  },
                ),
                (drag) => drag
                  ..onStart = _onDragStart
                  ..onUpdate = _onDragUpdate
                  ..onEnd = _onDragEnd,
              ),
      },
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPressStart: canPlayLive
            ? (_) => widget.onStartLivePlayback()
            : null,
        onLongPressEnd: canPlayLive ? (_) => widget.onStopLivePlayback() : null,
        child: ListenableBuilder(
          listenable: Listenable.merge([_offset, widget.pull]),
          builder: (_, child) {
            final offset = _offset.value;
            final scale = reduce
                ? 1.0
                : 1 - (1 - ImageViewerConfig.dismissMinScale) * _downOf(offset);
            final held = _grip + offset;
            return Opacity(
              opacity: _leaving && !reduce ? 1 - _motion.value.clamp(0, 1) : 1,
              child: Transform(
                transform: Matrix4.translationValues(held.dx, held.dy, 0)
                  ..multiply(Matrix4.diagonal3Values(scale, scale, 1))
                  ..multiply(
                    Matrix4.translationValues(-_grip.dx, -_grip.dy, 0),
                  ),
                child: child,
              ),
            );
          },
          child: Stack(
            children: [
              PageView.builder(
                controller: widget.pageController,
                // The physics snap to a page themselves; see
                // PhotoPageScrollPhysics for why the view's own snapping is
                // off.
                pageSnapping: false,
                physics: widget.zoomedIn
                    ? const NeverScrollableScrollPhysics()
                    : const PhotoPageScrollPhysics(),
                // Keeps the pages either side laid out, so a neighbor is
                // decoded before a swipe drags it in.
                allowImplicitScrolling: true,
                itemCount: math.max(widget.imageCount, 1),
                onPageChanged: widget.onPageChanged,
                itemBuilder: (_, index) => Center(
                  child: index == widget.currentIndex
                      ? widget.currentPhoto
                      : widget.neighborPhoto?.call(index) ??
                            (widget.loading
                                ? const QuarkLoader()
                                : const SizedBox.shrink()),
                ),
              ),
              if (widget.isLive && !widget.loading) ...[
                Positioned(
                  top: 12,
                  left: 12,
                  // Only a mouse or trackpad hovers, so touch keeps the
                  // press and hold.
                  child: MouseRegion(
                    onEnter: canPlayLive
                        ? (_) => widget.onStartLivePlayback()
                        : null,
                    onExit: canPlayLive
                        ? (_) => widget.onStopLivePlayback()
                        : null,
                    child: LiveBadge(
                      ready: widget.liveVideoReady,
                      unavailableMessage: widget.liveUnavailableMessage,
                      error: widget.liveVideoError,
                    ),
                  ),
                ),
                Positioned(
                  bottom: 12,
                  left: 12,
                  child: PhotoClipControls(
                    playing: widget.liveVideoPlaying,
                    muted: widget.liveVideoMuted,
                    onPlayToggle: !widget.liveVideoReady
                        ? null
                        : widget.liveVideoPlaying
                        ? widget.onStopLivePlayback
                        : widget.onStartLivePlayback,
                    onMuteToggle: widget.onToggleLiveMute,
                  ),
                ),
              ],
              if ((widget.isHdr || panoramaKind != null) && !widget.loading)
                Positioned(
                  top: 12,
                  left: 12,
                  right: 12,
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (widget.isHdr)
                          HdrBadge(
                            on: widget.hdrOn,
                            onToggle: widget.onToggleHdr,
                            unavailableMessage: hdrUnavailableMessage,
                          ),
                        if (widget.isHdr && panoramaKind != null)
                          const SizedBox(height: 8),
                        if (panoramaKind != null)
                          PanoramaBadge(
                            kind: panoramaKind,
                            viewFlat: widget.viewFlat,
                            onViewFlatChanged: widget.onViewFlatChanged,
                            motionLook: widget.motionLook,
                            onMotionLookChanged: widget.onMotionLookChanged,
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return Listener(
      // Runs before the drag hears of it, so its end can tell the two apart.
      onPointerCancel: (_) => _interrupted = true,
      child: detector,
    );
  }
}
