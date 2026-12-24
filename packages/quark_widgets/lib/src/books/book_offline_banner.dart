import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Quiet status banner shown across Books when the Quark is unreachable and
/// locally saved books are being displayed (#4920).
///
/// Reports how many reading positions are queued to sync back once reconnected
/// and provides a **Retry** button with a 48dp minimum touch target.
///
/// Key prefixes: `book_offline_banner` on the banner container and
/// `book_offline_banner_retry` on the Retry button.
///
/// ```dart
/// BookOfflineBanner(
///   headline: 'Offline — showing books saved on this phone',
///   detail: '2 reading positions will sync when you reconnect.',
///   onRetry: refresh,
/// );
/// ```
class BookOfflineBanner extends StatelessWidget {
  /// Creates an offline Books banner.
  const BookOfflineBanner({
    required this.onRetry,
    this.headline = 'Offline — showing books saved on this phone',
    this.detail = 'Reading progress will sync when you reconnect.',
    super.key,
  });

  /// Called when the reader taps **Retry** to reconnect.
  final VoidCallback onRetry;

  /// Primary plain-language status line.
  final String headline;

  /// Secondary plain-language line (such as queued reading-position sync info).
  final String detail;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Container(
      key: const ValueKey('book_offline_banner'),
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm,
      ),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          Icon(
            QuarkIcons.cloud_off_outlined,
            size: 18,
            color: tokens.secondaryForeground,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  headline,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: tokens.foreground,
                  ),
                ),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    style: TextStyle(
                      fontSize: 12,
                      color: tokens.secondaryForeground,
                    ),
                  ),
              ],
            ),
          ),
          TextButton(
            key: const ValueKey('book_offline_banner_retry'),
            onPressed: onRetry,
            style: TextButton.styleFrom(
              minimumSize: const Size(
                kMinInteractiveDimension,
                kMinInteractiveDimension,
              ),
            ),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}
