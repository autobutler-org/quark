import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_bar_chip.dart';

/// The microphone switch in a `QuarkRoomBar` (#5938): an icon and a word,
/// "Mute" while the microphone is on and "Muted" while it is off, so the
/// state never rests on color.
///
/// A screen reader hears a switch called "Mute microphone" that is on or off.
///
/// Key prefix: `room_bar_mute` on the switch.
///
/// ```dart
/// RoomMuteSwitch(isMuted: isMuted, onChanged: controller.setMuted);
/// ```
class RoomMuteSwitch extends StatelessWidget {
  /// Creates the switch, on when [isMuted].
  const RoomMuteSwitch({
    required this.isMuted,
    required this.onChanged,
    super.key,
  });

  /// Whether the microphone is muted.
  final bool isMuted;

  /// Called with whether to mute.
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    void toggle() => onChanged(!isMuted);
    return Semantics(
      container: true,
      toggled: isMuted,
      enabled: true,
      label: 'Mute microphone',
      onTap: toggle,
      excludeSemantics: true,
      child: QuarkBarChip(
        key: const ValueKey('room_bar_mute'),
        icon: isMuted ? QuarkIcons.mic_off : QuarkIcons.mic,
        label: isMuted ? 'Muted' : 'Mute',
        tooltip: isMuted ? 'Unmute microphone' : 'Mute microphone',
        active: isMuted,
        keepLabel: true,
        onPressed: toggle,
      ),
    );
  }
}
