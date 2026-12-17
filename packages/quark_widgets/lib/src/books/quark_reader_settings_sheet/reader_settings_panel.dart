import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The inside of `QuarkReaderSettingsSheet`, under its heading: the
/// sections, an optional Show reading tips action, and Reset to defaults at
/// the bottom of the scroll.
///
/// Key prefixes: `reader_show_tips`, `reader_reset`.
class ReaderSettingsPanel extends StatelessWidget {
  /// Creates the panel holding [sections].
  const ReaderSettingsPanel({
    required this.sections,
    required this.onReset,
    this.onShowTips,
    super.key,
  });

  /// The controls, top to bottom.
  final List<Widget> sections;

  /// Called when Show reading tips is tapped; null omits the button.
  final VoidCallback? onShowTips;

  /// Called when Reset to defaults is tapped.
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onShowTips = this.onShowTips;
    return SingleChildScrollView(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingLg,
        children: [
          ...sections,
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingSm,
            children: [
              if (onShowTips != null)
                OutlinedButton.icon(
                  key: const ValueKey('reader_show_tips'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(56),
                  ),
                  onPressed: onShowTips,
                  icon: const Icon(QuarkIcons.help_outline),
                  label: const Text('Show reading tips'),
                ),
              OutlinedButton.icon(
                key: const ValueKey('reader_reset'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                ),
                onPressed: onReset,
                icon: const Icon(QuarkIcons.restart),
                label: const Text('Reset to defaults'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
