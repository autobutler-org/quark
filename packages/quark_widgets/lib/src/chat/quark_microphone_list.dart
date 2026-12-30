import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/chat_microphone_item.dart';
import '../theme/quark_tokens.dart';

/// The microphones a voice room can use (#5986): "System default" and then
/// each of [microphones], with a check beside the one in use.
///
/// It is as tall as its rows and does not scroll by itself, so it goes in a
/// `QuarkSheet` or another scroll view.
///
/// Key prefixes: `microphone_list` on the list, `microphone_default` on the
/// system default, and `microphone_<id>` on each microphone.
///
/// ```dart
/// QuarkMicrophoneList(
///   microphones: microphones,
///   selectedId: controller.microphoneId,
///   onSelected: controller.chooseMicrophone,
/// );
/// ```
class QuarkMicrophoneList extends StatelessWidget {
  /// Creates the list of [microphones], with [selectedId] checked.
  const QuarkMicrophoneList({
    required this.microphones,
    required this.selectedId,
    required this.onSelected,
    super.key,
  });

  /// The microphones the system lists, in the order to show them.
  final List<ChatMicrophoneItem> microphones;

  /// The id of the microphone in use, or null for the system default.
  final String? selectedId;

  /// Called with the id of the microphone picked, or null for the system
  /// default.
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      key: const ValueKey('microphone_list'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (id, name) in [
          (null, 'System default'),
          for (final microphone in microphones)
            (microphone.id, microphone.name),
        ])
          ListTile(
            key: ValueKey('microphone_${id ?? 'default'}'),
            selected: id == selectedId,
            selectedColor: tokens.primary,
            title: Text(name),
            trailing: id == selectedId
                ? Icon(QuarkIcons.check, color: tokens.primary)
                : null,
            onTap: () => onSelected(id),
          ),
      ],
    );
  }
}
