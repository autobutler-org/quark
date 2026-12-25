import 'package:material_ui/material_ui.dart';

import '../../models/photo_comment_item.dart';
import '../../theme/quark_tokens.dart';

/// The row of reaction buttons in `PhotoCommentsPanel` (#4182): one large
/// button per [PhotoReactionKind], each with its picture, its name and how
/// many people chose it. The viewer's own choice is filled in; tapping it
/// again takes it back.
class PhotoReactionBar extends StatelessWidget {
  /// Creates the reaction bar.
  const PhotoReactionBar({
    required this.reactions,
    required this.myReaction,
    required this.onReact,
    this.enabled = true,
    super.key,
  });

  /// Everyone's reactions to the photo.
  final List<PhotoReactionEntry> reactions;

  /// The viewer's own reaction, or null for none.
  final PhotoReactionKind? myReaction;

  /// Called with the reaction the viewer chose, or with null when they tap
  /// their own reaction to take it back.
  final ValueChanged<PhotoReactionKind?> onReact;

  /// Whether the buttons respond. False while a change is being saved.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Wrap(
      spacing: tokens.spacingXs,
      runSpacing: tokens.spacingXs,
      children: [
        for (final kind in PhotoReactionKind.values)
          Builder(
            builder: (context) {
              final names = [
                for (final reaction in reactions)
                  if (reaction.kind == kind) reaction.username,
              ];
              final mine = kind == myReaction;
              final count = names.length;
              final onPressed = enabled
                  ? () => onReact(mine ? null : kind)
                  : null;
              return Tooltip(
                message: names.isEmpty ? kind.label : names.join(', '),
                child: Semantics(
                  button: true,
                  enabled: enabled,
                  selected: mine,
                  onTap: onPressed,
                  label: count == 0 ? kind.label : '${kind.label}, $count',
                  excludeSemantics: true,
                  child: OutlinedButton(
                    key: ValueKey('photo_reaction_${kind.apiValue}'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(64, 56),
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingSm,
                        vertical: tokens.spacingXs,
                      ),
                      backgroundColor: mine
                          ? theme.colorScheme.primaryContainer
                          : null,
                      side: BorderSide(
                        color: mine
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outlineVariant,
                      ),
                    ),
                    onPressed: onPressed,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          count == 0 ? kind.emoji : '${kind.emoji} $count',
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(kind.label, style: theme.textTheme.labelSmall),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}
