import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/hdr_copy.dart';
import 'package:quark/widgets/image_viewer/photo_page_scroll_physics.dart';
import 'package:quark/widgets/image_viewer/single_finger_vertical_drag.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The swipeable photo surface, with the Live Photo badge, the buttons and
/// the press-and-hold that play a photo's paired clip, and the gestures that
/// dismiss the mobile drawer and close the viewer on a swipe down.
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
/// A swipe sideways turns the page, a swipe down pulls the photo after the
/// finger and closes the viewer through [onSwipeDown] once it has gone far or
/// fast enough (#3358). Zoomed in, the caller passes no [onSwipeDown] and
/// [zoomedIn], and every drag pans the photo instead (#1707).
///
/// A panorama or a 360 photo carries a [PanoramaBadge] in the top right
/// corner, under the HDR badge when the photo has both, with the View flat
/// toggle that switches between looking around and the plain image (#4192).
/// While it is looked around in, the caller passes [zoomedIn] too, so the
/// drags go to the panorama or the sphere.
class PhotoArea extends StatefulWidget {
  /// The photo for [currentIndex]; every other page shows a spinner.
  final Widget currentPhoto;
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

  /// Tapping the photo closes the mobile drawer; null wherever a tap should
  /// do nothing.
  final VoidCallback? onTapDismissSidebar;

  /// Called when a swipe down asks to close the viewer; null turns the
  /// gesture off. Only one finger pulls: a second hands the gesture to the
  /// zoom's pinch. A mouse never drags it: on a desktop the photo is not
  /// something the pointer pulls around.
  final VoidCallback? onSwipeDown;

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
    this.onTapDismissSidebar,
    this.onSwipeDown,
    this.panoramaKind,
    this.viewFlat = false,
    this.onViewFlatChanged,
    this.motionLook = false,
    this.onMotionLookChanged,
  });

  @override
  State<PhotoArea> createState() => _PhotoAreaState();
}

class _PhotoAreaState extends State<PhotoArea> {
  /// How far down the current swipe has pulled the photo.
  double _pull = 0;

  void _onPullUpdate(DragUpdateDetails details) =>
      setState(() => _pull = math.max(0, _pull + details.delta.dy));

  void _onPullEnd(DragEndDetails details) {
    final close =
        _pull >= ImageViewerConfig.dismissDragDistance ||
        (details.primaryVelocity ?? 0) >=
            ImageViewerConfig.dismissFlingVelocity;
    setState(() => _pull = 0);
    if (close) widget.onSwipeDown?.call();
  }

  @override
  Widget build(BuildContext context) {
    final onSwipeDown = widget.onSwipeDown;
    final canPlayLive = widget.isLive && widget.liveVideoReady;
    final panoramaKind = widget.panoramaKind;
    return RawGestureDetector(
      gestures: {
        if (onSwipeDown != null)
          SingleFingerVerticalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                SingleFingerVerticalDragGestureRecognizer
              >(
                // Only a finger or a pen pulls the photo down.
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
                  ..onUpdate = _onPullUpdate
                  ..onEnd = _onPullEnd
                  ..onCancel = () => setState(() => _pull = 0),
              ),
      },
      child: GestureDetector(
        onTap: widget.onTapDismissSidebar,
        onLongPressStart: canPlayLive
            ? (_) => widget.onStartLivePlayback()
            : null,
        onLongPressEnd: canPlayLive ? (_) => widget.onStopLivePlayback() : null,
        child: Transform.translate(
          offset: Offset(0, _pull),
          child: Stack(
            children: [
              // The viewer is index-based and only ever holds the bytes for
              // the photo on screen, so the pages the finger drags in from
              // show a spinner until _navigate has loaded them.
              PageView.builder(
                controller: widget.pageController,
                // The physics snap to a page themselves; see
                // PhotoPageScrollPhysics for why the view's own snapping is
                // off.
                pageSnapping: false,
                physics: widget.zoomedIn
                    ? const NeverScrollableScrollPhysics()
                    : const PhotoPageScrollPhysics(),
                itemCount: math.max(widget.imageCount, 1),
                onPageChanged: widget.onPageChanged,
                itemBuilder: (_, index) => Center(
                  child: index == widget.currentIndex
                      ? widget.currentPhoto
                      : const QuarkLoader(),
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
  }
}
