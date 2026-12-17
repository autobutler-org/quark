import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The top of `QuarkReaderPanel`: a handle on a phone's sheet, then the
/// panel's title and its close button.
class ReaderPanelHeader extends StatelessWidget {
  /// Creates the header titled [title].
  const ReaderPanelHeader({
    required this.title,
    required this.onClose,
    required this.closeKey,
    required this.showHandle,
    super.key,
  });

  /// The heading.
  final String title;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  /// The close button's key.
  final Key closeKey;

  /// Whether to show the handle a phone's bottom sheet has.
  final bool showHandle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHandle)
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
                key: closeKey,
                tooltip: 'Close',
                icon: const Icon(QuarkIcons.close),
                color: tokens.secondaryForeground,
                iconSize: 28,
                onPressed: onClose,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
