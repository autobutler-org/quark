import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Prompts the user to add a recovery-phrase backup when chat or vault keys
/// were set up without one (#3530).
///
/// Uses [QuarkTokens] so light/dark and theme color overrides apply cleanly,
/// and wraps at narrow viewports so long copy and button remain accessible at
/// large text scales.
///
/// Keys: `recovery_phrase_wrap_banner`, `add_recovery_phrase_banner_button`.
class RecoveryPhraseWrapBanner extends StatelessWidget {
  /// Creates the banner.
  const RecoveryPhraseWrapBanner({required this.onAdd, super.key});

  /// Called when the user taps **Add recovery phrase**.
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Material(
      key: const ValueKey('recovery_phrase_wrap_banner'),
      color: tokens.warning.withValues(alpha: 0.15),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(QuarkIcons.key, size: 18, color: tokens.warning),
                  SizedBox(width: tokens.spacingSm),
                  Flexible(
                    child: Text(
                      'No recovery phrase backup.',
                      style: TextStyle(fontSize: 13, color: tokens.foreground),
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              key: const ValueKey('add_recovery_phrase_banner_button'),
              onPressed: onAdd,
              child: const Text('Add recovery phrase'),
            ),
          ],
        ),
      ),
    );
  }
}
