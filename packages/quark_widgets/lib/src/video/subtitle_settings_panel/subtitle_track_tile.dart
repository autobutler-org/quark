import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// One row of the subtitle panel's track list: the track's name, an optional
/// second line, a check while it is the one on, or a plain explanation when
/// the track is not available.
class SubtitleTrackTile extends StatelessWidget {
  /// Creates a row named [label].
  const SubtitleTrackTile({
    required this.label,
    required this.selected,
    required this.onTap,
    this.detail,
    this.unavailableReason,
    super.key,
  });

  /// The track's name, such as "English" or "Off".
  final String label;

  /// A second line, such as the file name or "In video". Null shows none.
  final String? detail;

  /// Plain explanation shown when the track cannot be turned on. When set,
  /// the row is disabled and shows this explanation under the track name.
  final String? unavailableReason;

  /// Whether this is the track on now.
  final bool selected;

  /// Called when the row is tapped; null when disabled.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final detail = this.detail;
    final reason = unavailableReason;
    final available = reason == null;
    final muted = TextStyle(color: tokens.mutedForeground);
    final Widget? subtitle = switch ((detail, reason)) {
      (null, null) => null,
      (final d?, null) => Text(d, maxLines: 1, overflow: TextOverflow.ellipsis),
      (null, final r?) => Text(r, style: muted),
      (final d?, final r?) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(d, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted),
          Text(r, style: muted),
        ],
      ),
    };
    return ListTile(
      dense: true,
      enabled: available,
      selected: available && selected,
      selectedColor: tokens.primary,
      title: Text(label, style: available ? null : muted),
      subtitle: subtitle,
      trailing: available && selected
          ? Icon(QuarkIcons.check, color: tokens.primary)
          : null,
      onTap: available ? onTap : null,
    );
  }
}
