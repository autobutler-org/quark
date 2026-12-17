import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_bar_icon_button.dart';
import '../../theme/quark_tokens.dart';

/// The read-only speaker notes panel shown below the slide stage when toggled
/// open.
class PresentationNotesPanel extends StatelessWidget {
  /// Creates a notes panel showing [notes].
  const PresentationNotesPanel({
    required this.notes,
    required this.maxHeight,
    this.onClose,
    super.key,
  });

  /// Plain-text speaker notes for the current slide; empty when none exist.
  final String notes;

  /// Maximum vertical height the panel may occupy, so the slide stage above
  /// keeps enough room on short viewports.
  final double maxHeight;

  /// Called when the close button is tapped.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final trimmed = notes.trim();
    return Container(
      key: const ValueKey('presentation_notes_panel'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(
              left: tokens.spacingMd,
              right: tokens.spacingXs,
              top: tokens.spacingXs,
            ),
            child: Row(
              spacing: tokens.spacingSm,
              children: [
                Icon(
                  QuarkIcons.notes_rounded,
                  size: 18,
                  color: tokens.mutedForeground,
                ),
                Expanded(
                  child: Text(
                    'Speaker notes',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: tokens.foreground,
                    ),
                  ),
                ),
                if (onClose != null)
                  QuarkBarIconButton(
                    key: const ValueKey('presentation_notes_close'),
                    icon: QuarkIcons.close,
                    tooltip: 'Hide speaker notes',
                    onPressed: onClose,
                  ),
              ],
            ),
          ),
          Flexible(
            child: SelectionArea(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  tokens.spacingMd,
                  tokens.spacingXs,
                  tokens.spacingMd,
                  tokens.spacingMd,
                ),
                child: Text(
                  trimmed.isEmpty ? 'No speaker notes for this slide.' : notes,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: trimmed.isEmpty
                        ? tokens.mutedForeground
                        : tokens.foreground,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
