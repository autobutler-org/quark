import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/hdr_copy.dart';
import 'package:quark/widgets/image_viewer/photo_page_scroll_physics.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/layout/pull_to_dismiss.dart';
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
/// [PullToDismiss] does the pulling, and says what reduced motion drops.
///
/// A panorama or a 360 photo carries a [PanoramaBadge] in the top right
/// corner, under the HDR badge when the photo has both, with the View flat
/// toggle that switches between looking around and the plain image (#4192).
/// While it is looked around in, the caller passes [zoomedIn] too, so the
/// drags go to the panorama or the sphere.
class PhotoArea extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final canPlayLive = isLive && liveVideoReady;
    final panoramaKind = this.panoramaKind;
    return PullToDismiss(
      onSwipeDown: onSwipeDown,
      onSwipeUp: onSwipeUp,
      onDismissInfo: onDismissInfo,
      pull: pull,
      child: GestureDetector(
        onTap: onTap,
        onLongPressStart: canPlayLive ? (_) => onStartLivePlayback() : null,
        onLongPressEnd: canPlayLive ? (_) => onStopLivePlayback() : null,
        child: Stack(
          children: [
            PageView.builder(
              controller: pageController,
              // The physics snap to a page themselves; see
              // PhotoPageScrollPhysics for why the view's own snapping is
              // off.
              pageSnapping: false,
              physics: zoomedIn
                  ? const NeverScrollableScrollPhysics()
                  : const PhotoPageScrollPhysics(),
              // Keeps the pages either side laid out, so a neighbor is
              // decoded before a swipe drags it in.
              allowImplicitScrolling: true,
              itemCount: math.max(imageCount, 1),
              onPageChanged: onPageChanged,
              itemBuilder: (_, index) => Center(
                child: index == currentIndex
                    ? currentPhoto
                    : neighborPhoto?.call(index) ??
                          (loading
                              ? const QuarkLoader()
                              : const SizedBox.shrink()),
              ),
            ),
            if (isLive && !loading) ...[
              Positioned(
                top: 12,
                left: 12,
                // Only a mouse or trackpad hovers, so touch keeps the
                // press and hold.
                child: MouseRegion(
                  onEnter: canPlayLive ? (_) => onStartLivePlayback() : null,
                  onExit: canPlayLive ? (_) => onStopLivePlayback() : null,
                  child: LiveBadge(
                    ready: liveVideoReady,
                    unavailableMessage: liveUnavailableMessage,
                    error: liveVideoError,
                  ),
                ),
              ),
              Positioned(
                bottom: 12,
                left: 12,
                child: PhotoClipControls(
                  playing: liveVideoPlaying,
                  muted: liveVideoMuted,
                  onPlayToggle: !liveVideoReady
                      ? null
                      : liveVideoPlaying
                      ? onStopLivePlayback
                      : onStartLivePlayback,
                  onMuteToggle: onToggleLiveMute,
                ),
              ),
            ],
            if ((isHdr || panoramaKind != null) && !loading)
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
                      if (isHdr)
                        HdrBadge(
                          on: hdrOn,
                          onToggle: onToggleHdr,
                          unavailableMessage: hdrUnavailableMessage,
                        ),
                      if (isHdr && panoramaKind != null)
                        const SizedBox(height: 8),
                      if (panoramaKind != null)
                        PanoramaBadge(
                          kind: panoramaKind,
                          viewFlat: viewFlat,
                          onViewFlatChanged: onViewFlatChanged,
                          motionLook: motionLook,
                          onMotionLookChanged: onMotionLookChanged,
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
