import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../core/quark_tappable.dart';
import '../layout/quark_bar_icon_button.dart';
import '../theme/quark_tokens.dart';
import 'quark_room_bar/room_mute_switch.dart';

/// The bar shown on every page while you are in a voice room (#5938): the
/// channel, who is talking, mute, the camera (#5845), and leave. Tapping the
/// rest of it opens the channel.
///
/// It is as tall as its content and as wide as it is given, so it stacks with
/// the bar for music and voice messages in a column, under the message box
/// rather than over it. Where large text leaves too little width for the
/// words, the controls move to a line of their own.
///
/// Someone who may not talk, [canTalk] false, sees "Listening" and neither a
/// mute switch nor a camera button. While [isReconnecting] a `QuarkLoader` takes the place of the icon
/// and "Reconnecting" the place of who is talking, and a screen reader is
/// told. Who is talking changes too often to announce, and is read when the
/// bar is.
///
/// Keys: `room_bar` on the bar, `room_bar_open` on the part that opens the
/// channel, `room_bar_mute` on the mute switch, `room_bar_listening` on the
/// word in its place, `room_bar_microphones` on the button that opens the list
/// of microphones, `room_bar_camera` on the camera button, and
/// `room_bar_leave` on leave.
///
/// ```dart
/// QuarkRoomBar(
///   title: '#general',
///   talkingNames: controller.talkingNames,
///   isMuted: controller.isMuted,
///   onMutedChanged: controller.setMuted,
///   onLeave: controller.leave,
///   onOpen: openChannel,
/// );
/// ```
class QuarkRoomBar extends StatelessWidget {
  /// Creates the bar for the room of the channel called [title].
  const QuarkRoomBar({
    required this.title,
    required this.talkingNames,
    required this.isMuted,
    required this.onMutedChanged,
    required this.onLeave,
    required this.onOpen,
    this.canTalk = true,
    this.isReconnecting = false,
    this.onChooseMicrophone,
    this.isCameraOn = false,
    this.onCameraChanged,
    this.soundOutput,
    super.key,
  });

  /// The channel, as its header names it: `#general`, or the other person in
  /// a direct message.
  final String title;

  /// The names of everyone talking now, in the order to name them.
  final List<String> talkingNames;

  /// Whether the microphone is muted.
  final bool isMuted;

  /// Whether the person may talk in the room. False leaves mute out and says
  /// they are listening.
  final bool canTalk;

  /// Whether the connection dropped and the app is rejoining.
  final bool isReconnecting;

  /// Called with whether to mute when the switch is pressed.
  final ValueChanged<bool> onMutedChanged;

  /// Called when leave is pressed.
  final VoidCallback onLeave;

  /// Called when the rest of the bar is tapped, to open the channel.
  final VoidCallback onOpen;

  /// Called to show the microphones to choose from, as a
  /// `QuarkMicrophoneList`. Null leaves its button out, as [canTalk] false
  /// does.
  final VoidCallback? onChooseMicrophone;

  /// Whether the person's camera is on.
  final bool isCameraOn;

  /// Called with whether to turn the camera on when its button is pressed.
  /// Null leaves the button out, as [canTalk] false does.
  final ValueChanged<bool>? onCameraChanged;

  /// A phone's sound output button, before leave. Null leaves it out.
  final Widget? soundOutput;

  /// The narrowest the bar keeps everything on one line at normal text size,
  /// with one button besides mute and leave.
  static const double _oneLineWidth = 292;

  /// The line under the channel for the people called [names].
  static String talking(List<String> names) => switch (names) {
    [] => 'Nobody is talking',
    [final one] => '$one is talking',
    [final one, final two] => '$one and $two are talking',
    _ => 'Several people are talking',
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final status = isReconnecting ? 'Reconnecting' : talking(talkingNames);
    final radius = BorderRadius.circular(tokens.radiusMd);

    final open = Tooltip(
      message: 'Open $title',
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        button: true,
        liveRegion: isReconnecting,
        label: 'Voice in $title. $status',
        hint: 'Opens the channel',
        onTap: onOpen,
        excludeSemantics: true,
        child: QuarkTappable(
          key: const ValueKey('room_bar_open'),
          onTap: onOpen,
          borderRadius: radius,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            child: Row(
              spacing: tokens.spacingSm,
              children: [
                if (isReconnecting)
                  const QuarkLoader(size: 18)
                else
                  Icon(QuarkIcons.headphones, size: 18, color: tokens.primary),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: tokens.cardForeground,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: tokens.mutedForeground,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final controls = [
      if (canTalk) ...[
        RoomMuteSwitch(isMuted: isMuted, onChanged: onMutedChanged),
        if (onChooseMicrophone case final choose?)
          QuarkBarIconButton(
            key: const ValueKey('room_bar_microphones'),
            icon: QuarkIcons.expand_more,
            tooltip: 'Choose microphone',
            onPressed: choose,
          ),
        if (onCameraChanged case final change?)
          QuarkBarIconButton(
            key: const ValueKey('room_bar_camera'),
            icon: isCameraOn
                ? QuarkIcons.videocam_outlined
                : QuarkIcons.videocam_off,
            tooltip: isCameraOn ? 'Turn camera off' : 'Turn camera on',
            selected: isCameraOn,
            onPressed: () => change(!isCameraOn),
          ),
      ] else
        Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.spacingXs),
          child: Text(
            'Listening',
            key: const ValueKey('room_bar_listening'),
            style: TextStyle(color: tokens.secondaryForeground, fontSize: 14),
          ),
        ),
      ?soundOutput,
      QuarkBarIconButton(
        key: const ValueKey('room_bar_leave'),
        icon: QuarkIcons.leave_room,
        tooltip: 'Leave voice',
        destructive: true,
        onPressed: onLeave,
      ),
    ];

    return Material(
      key: const ValueKey('room_bar'),
      color: tokens.card,
      shape: Border(top: BorderSide(color: tokens.border)),
      child: Padding(
        // Its icon starts where the messages above it do.
        padding: EdgeInsetsDirectional.fromSTEB(
          tokens.spacingMd,
          tokens.spacingXs,
          tokens.spacingSm,
          tokens.spacingXs,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final buttons = [
              onChooseMicrophone,
              onCameraChanged,
              soundOutput,
            ].nonNulls.length;
            final needed = MediaQuery.textScalerOf(context).scale(
              _oneLineWidth +
                  kMinInteractiveDimension * math.max(0, buttons - 1),
            );
            if (constraints.maxWidth >= needed) {
              return Row(
                children: [
                  Expanded(child: open),
                  ...controls,
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                open,
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: controls,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
