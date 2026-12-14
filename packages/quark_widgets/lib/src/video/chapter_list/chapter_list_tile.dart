import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One row of `ChapterList`: the chapter's start time and its name,
/// highlighted while it is the one playing.
class ChapterListTile extends StatelessWidget {
  /// Creates a row for a chapter named [label] starting at [time].
  const ChapterListTile({
    required this.time,
    required this.label,
    required this.current,
    required this.onTap,
    super.key,
  });

  /// Where the chapter starts, as the player writes a time ("5:30").
  final String time;

  /// The chapter's name.
  final String label;

  /// Whether this chapter is the one playing.
  final bool current;

  /// Called when the row is tapped.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListTile(
      dense: true,
      selected: current,
      selectedColor: tokens.primary,
      leading: SizedBox(
        width: 64,
        child: Text(
          time,
          style: TextStyle(
            color: current ? tokens.primary : tokens.mutedForeground,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
      onTap: onTap,
    );
  }
}
