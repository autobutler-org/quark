import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/book_lookup_item.dart';
import '../../theme/quark_tokens.dart';

/// The top bar of `QuarkBookLookupSheet`: headword, IPA pronunciation,
/// inline language switch chips (when >= 2 languages are installed), close
/// button, and optional inflected-form subtitle.
class BookLookupSheetHeader extends StatelessWidget {
  /// Creates the lookup sheet header.
  const BookLookupSheetHeader({
    required this.title,
    required this.surfaceColor,
    required this.textColor,
    required this.mutedColor,
    required this.accentColor,
    required this.borderColor,
    required this.onClose,
    this.ipa,
    this.subtitle,
    this.languages = const [],
    this.activeLanguageCode,
    this.onSelectLanguage,
    super.key,
  });

  /// Headword or queried term displayed at the top of the sheet.
  final String title;

  /// Optional IPA pronunciation shown beside [title].
  final String? ipa;

  /// Optional subtitle (for example `Form of run (from "running")`).
  final String? subtitle;

  /// Installed languages available for one-tap switching; shown when >= 2.
  final List<BookLookupLanguageOption> languages;

  /// Currently selected language code.
  final String? activeLanguageCode;

  /// Called when the reader taps a language pill.
  final ValueChanged<String>? onSelectLanguage;

  /// Sheet background color matching the active reader page.
  final Color surfaceColor;

  /// Primary text color matching the active reader page.
  final Color textColor;

  /// Secondary text and icon color matching the active reader page.
  final Color mutedColor;

  /// Accent color for the active language pill.
  final Color accentColor;

  /// Border color for inactive language pills.
  final Color borderColor;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final showLanguages = languages.length >= 2 && onSelectLanguage != null;
    final ipaText = ipa?.trim() ?? '';
    final subText = subtitle?.trim() ?? '';

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        tokens.spacingMd,
        tokens.spacingXs,
        tokens.spacingXs,
        tokens.spacingXs,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingXs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: textColor,
                        ),
                      ),
                    ),
                    if (ipaText.isNotEmpty)
                      Text(
                        ipaText,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: mutedColor,
                        ),
                      ),
                  ],
                ),
              ),
              if (showLanguages)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: tokens.spacingXs,
                  children: [
                    for (final option in languages)
                      ChoiceChip(
                        mouseCursor: WidgetStateMouseCursor.clickable,
                        key: ValueKey('book_lookup_lang_${option.code}'),
                        label: Text(option.label),
                        selected: option.code == activeLanguageCode,
                        showCheckmark: false,
                        onSelected: (_) => onSelectLanguage!(option.code),
                        labelStyle: theme.textTheme.labelMedium?.copyWith(
                          color: option.code == activeLanguageCode
                              ? accentColor
                              : textColor,
                          fontWeight: option.code == activeLanguageCode
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                        side: BorderSide(
                          color: option.code == activeLanguageCode
                              ? accentColor
                              : borderColor,
                        ),
                        backgroundColor: surfaceColor,
                        selectedColor: accentColor.withValues(alpha: 0.14),
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        visualDensity: VisualDensity.standard,
                      ),
                  ],
                ),
              IconButton(
                key: const ValueKey('book_lookup_close'),
                tooltip: 'Close',
                icon: const Icon(QuarkIcons.close),
                color: mutedColor,
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(
                    Size.square(kMinInteractiveDimension),
                  ),
                ),
                onPressed: onClose,
              ),
            ],
          ),
          if (subText.isNotEmpty)
            Padding(
              padding: EdgeInsetsDirectional.only(end: tokens.spacingSm),
              child: Text(
                subText,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: mutedColor,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
