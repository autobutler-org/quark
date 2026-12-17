import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_bar_icon_button.dart';
import '../../theme/quark_tokens.dart';

/// A dismissible notice shown above a presentation when some items in the
/// original file could not be shown.
class PresentationWarningsBanner extends StatelessWidget {
  /// Creates a notice for [warningCount] skipped or simplified items.
  const PresentationWarningsBanner({
    required this.warningCount,
    this.onDismiss,
    super.key,
  });

  /// How many items the server left out or simplified.
  final int warningCount;

  /// Called when the reader dismisses the notice. Null hides the close button.
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final message = warningCount == 1
        ? 'One part of this presentation could not be shown.'
        : 'Some parts of this presentation could not be shown.';
    return DecoratedBox(
      key: const ValueKey('presentation_warnings_banner'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.warning)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Row(
          spacing: tokens.spacingSm,
          children: [
            Icon(QuarkIcons.warning_amber, color: tokens.warning),
            Expanded(child: Text(message)),
            if (onDismiss != null)
              QuarkBarIconButton(
                key: const ValueKey('presentation_warnings_dismiss'),
                icon: QuarkIcons.close,
                tooltip: 'Dismiss notice',
                onPressed: onDismiss,
              ),
          ],
        ),
      ),
    );
  }
}
