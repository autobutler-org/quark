import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// Displays an actionable error message supplied by the app's `Errors` helper.
class GoogleDriveErrorBanner extends StatelessWidget {
  /// Creates an error banner showing [message].
  const GoogleDriveErrorBanner({required this.message, super.key});

  /// User-facing error sentence produced by the app.
  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Container(
      key: const ValueKey('gdrive_error_banner'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.error),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(QuarkIcons.error_outline, color: tokens.error, size: 20),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Text(
              message,
              style: textTheme.bodyMedium?.copyWith(color: tokens.foreground),
            ),
          ),
        ],
      ),
    );
  }
}
