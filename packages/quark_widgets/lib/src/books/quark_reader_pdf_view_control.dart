import 'package:material_ui/material_ui.dart';

import '../models/pdf_view_mode.dart';
import '../theme/quark_tokens.dart';

/// The View section of a PDF reader's panel (#4903, #4904): a "View" heading
/// over one large button per [PdfViewMode] (One page, Two pages, Scrolling),
/// a "Fit" heading over one per [PdfPageFit] (Whole page, Page width), the
/// chosen one of each filled, and a "Trim margins" switch that cuts off white
/// borders so the text fills the screen.
///
/// While Two pages is chosen, a note says it needs a wide screen, and a
/// "Cover on its own" switch shows: on, the first page stands alone so the
/// facing pages after it line up as the book printed them.
///
/// It holds no choice of its own: [mode], [fit], [coverAlone] and
/// [trimMargins] come from the caller, and a tap calls [onModeChanged],
/// [onFitChanged], [onCoverAloneChanged] or [onTrimMarginsChanged]. Nothing in
/// it moves, so it needs nothing for reduced motion.
///
/// Key prefixes: `reader_pdf_mode_<mode>` on each mode button,
/// `reader_pdf_fit_<fit>` on each fit button (the enum names, such as
/// `reader_pdf_mode_onePage`), `reader_pdf_cover_alone` on the cover switch,
/// and `reader_pdf_trim_margins` on the trim margins switch.
///
/// ```dart
/// QuarkReaderPdfViewControl(
///   mode: view.mode,
///   fit: view.fit,
///   coverAlone: view.coverAlone,
///   trimMargins: view.trimMargins,
///   onModeChanged: controller.setViewMode,
///   onFitChanged: controller.setPageFit,
///   onCoverAloneChanged: controller.setCoverAlone,
///   onTrimMarginsChanged: controller.setTrimMargins,
/// );
/// ```
class QuarkReaderPdfViewControl extends StatelessWidget {
  /// Creates the control with [mode] and [fit] chosen.
  const QuarkReaderPdfViewControl({
    required this.mode,
    required this.fit,
    required this.coverAlone,
    required this.onModeChanged,
    required this.onFitChanged,
    required this.onCoverAloneChanged,
    this.trimMargins = false,
    this.onTrimMarginsChanged,
    super.key,
  });

  /// The height of every button, larger than the 48dp minimum.
  static const double buttonHeight = 56;

  /// How the pages are laid out.
  final PdfViewMode mode;

  /// How a page is sized to the screen.
  final PdfPageFit fit;

  /// Whether the first page stands alone in [PdfViewMode.twoPages].
  final bool coverAlone;

  /// Called with the mode tapped.
  final ValueChanged<PdfViewMode> onModeChanged;

  /// Called with the fit tapped.
  final ValueChanged<PdfPageFit> onFitChanged;

  /// Called when the "Cover on its own" switch is flipped.
  final ValueChanged<bool> onCoverAloneChanged;

  /// Whether white borders around the ink are trimmed so text fills the
  /// screen (#4904).
  final bool trimMargins;

  /// Called when the "Trim margins" switch is flipped; null hides the switch.
  final ValueChanged<bool>? onTrimMarginsChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final heading = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w600,
    );
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.fromHeight(buttonHeight)),
      padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 4)),
    );
    Widget choice(String key, String label, bool selected, VoidCallback tap) =>
        Expanded(
          child: Semantics(
            selected: selected,
            button: true,
            label: label,
            excludeSemantics: true,
            onTap: tap,
            child: selected
                ? FilledButton(
                    key: ValueKey(key),
                    style: style,
                    onPressed: tap,
                    child: Text(label, textAlign: TextAlign.center),
                  )
                : OutlinedButton(
                    key: ValueKey(key),
                    style: style,
                    onPressed: tap,
                    child: Text(label, textAlign: TextAlign.center),
                  ),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Text('View', style: heading),
        Row(
          spacing: tokens.spacingSm,
          children: [
            for (final each in PdfViewMode.values)
              choice(
                'reader_pdf_mode_${each.name}',
                each.label,
                each == mode,
                () => onModeChanged(each),
              ),
          ],
        ),
        if (mode == PdfViewMode.twoPages) ...[
          Text(
            'Two pages show side by side when the screen is wider than it '
            'is tall.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: tokens.mutedForeground,
            ),
          ),
          SwitchListTile(
            key: const ValueKey('reader_pdf_cover_alone'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Cover on its own'),
            subtitle: const Text(
              'The first page stands alone, so facing pages line up.',
            ),
            value: coverAlone,
            onChanged: onCoverAloneChanged,
          ),
        ],
        Text('Fit', style: heading),
        Row(
          spacing: tokens.spacingSm,
          children: [
            for (final each in PdfPageFit.values)
              choice(
                'reader_pdf_fit_${each.name}',
                each.label,
                each == fit,
                () => onFitChanged(each),
              ),
          ],
        ),
        if (onTrimMarginsChanged case final onTrim?)
          SwitchListTile(
            key: const ValueKey('reader_pdf_trim_margins'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Trim margins'),
            subtitle: const Text(
              'Cut off white borders so the text fills the screen.',
            ),
            value: trimMargins,
            onChanged: onTrim,
          ),
      ],
    );
  }
}
