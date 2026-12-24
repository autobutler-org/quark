// cspell:ignore opds
import 'package:material_ui/material_ui.dart';

import '../../core/copy_button.dart';
import '../../theme/quark_tokens.dart';

/// Labeled monospace value row with an optional [CopyButton] used inside
/// [OpdsSetupRevealDialog].
class OpdsSetupCopyBox extends StatelessWidget {
  /// Creates a labeled copyable value box.
  const OpdsSetupCopyBox({
    required this.label,
    required this.value,
    required this.valueKey,
    this.copyKey,
    this.onCopy,
    this.copyUnavailableReason,
    this.emphasize = false,
    super.key,
  });

  /// Field label rendered above the value box.
  final String label;

  /// Monospace value displayed inside the box and handed to [onCopy].
  final String value;

  /// Key attached to the rendered value [Text].
  final Key valueKey;

  /// Optional key wrapping the [CopyButton] so callers and tests can target a
  /// specific row's copy action.
  final Key? copyKey;

  /// Called with [value] when the copy button is pressed; null hides the
  /// button.
  final Future<void> Function(String text)? onCopy;

  /// Optional reason copying is unavailable right now.
  final String? copyUnavailableReason;

  /// Whether to render the value larger and bolder (for one-time passwords).
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final baseStyle = emphasize
        ? theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)
        : theme.textTheme.bodyMedium;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: tokens.secondaryForeground,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingSm,
            vertical: tokens.spacingXs,
          ),
          decoration: BoxDecoration(
            color: tokens.input,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            border: Border.all(color: tokens.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  value,
                  key: valueKey,
                  style: baseStyle?.copyWith(
                    fontFamily: 'monospace',
                    color: tokens.foreground,
                    letterSpacing: emphasize ? 0.8 : 0.2,
                  ),
                ),
              ),
              if (onCopy != null)
                KeyedSubtree(
                  key: copyKey,
                  child: CopyButton(
                    text: value,
                    onCopy: onCopy!,
                    unavailableReason: copyUnavailableReason,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
