import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// One row of the subtitle panel's track list: the track's name, an optional
/// second line, and a check while it is the one on.
class SubtitleTrackTile extends StatelessWidget {
  /// Creates a row named [label].
  const SubtitleTrackTile({
    required this.label,
    required this.selected,
    required this.onTap,
    this.detail,
    super.key,
  });

  /// The track's name, such as "English" or "Off".
  final String label;

  /// A second line, such as the file name. Null shows none.
  final String? detail;

  /// Whether this is the track on now.
  final bool selected;

  /// Called when the row is tapped.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final detail = this.detail;
    return ListTile(
      dense: true,
      selected: selected,
      selectedColor: tokens.primary,
      title: Text(label),
      subtitle: detail == null
          ? null
          : Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: selected ? Icon(QuarkIcons.check, color: tokens.primary) : null,
      onTap: onTap,
    );
  }
}
