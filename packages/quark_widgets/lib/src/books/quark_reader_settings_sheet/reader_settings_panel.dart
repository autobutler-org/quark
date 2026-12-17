import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The inside of `QuarkReaderSettingsSheet`: a header with the title and a
/// close button, the sections scrolling under it, and Reset to defaults at
/// the bottom of the scroll.
///
/// Key prefixes: `reader_settings_panel`, `reader_settings_close` and
/// `reader_reset`.
class ReaderSettingsPanel extends StatelessWidget {
  /// Creates the panel titled [title].
  const ReaderSettingsPanel({
    required this.title,
    required this.sections,
    required this.onReset,
    required this.onClose,
    required this.compact,
    super.key,
  });

  /// The heading.
  final String title;

  /// The controls, top to bottom.
  final List<Widget> sections;

  /// Called when Reset to defaults is tapped.
  final VoidCallback onReset;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  /// Whether the panel is the phone's bottom sheet, which keeps clear of the
  /// bottom system inset and shows a handle.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return SafeArea(
      key: const ValueKey('reader_settings_panel'),
      top: false,
      bottom: compact,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (compact)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingSm),
              child: Center(
                child: Container(
                  width: 32,
                  height: 4,
                  decoration: BoxDecoration(
                    color: tokens.mutedForeground,
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              tokens.spacingMd,
              tokens.spacingXs,
              tokens.spacingXs,
              0,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('reader_settings_close'),
                  tooltip: 'Close',
                  icon: const Icon(QuarkIcons.close),
                  color: tokens.secondaryForeground,
                  iconSize: 28,
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacingLg,
                children: [
                  ...sections,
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
            ),
          ),
        ],
      ),
    );
  }
}
