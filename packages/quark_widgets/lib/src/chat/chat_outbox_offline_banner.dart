import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Subtle status banner shown in Chat when the Quark cannot be reached or
/// durable outbox storage is limited (#3702).
///
/// The app supplies plain-language [message] and optional [detail] from
/// `Errors`; this widget only renders them and dispatches [onTryAgain].
///
/// Key prefixes: `chat_outbox_offline_banner` on the banner container and
/// `chat_outbox_offline_try_again` on the retry button.
///
/// ```dart
/// ChatOutboxOfflineBanner(
///   message:
///       "Can't reach your Quark. Messages you send will wait until you reconnect.",
///   onTryAgain: () {},
/// );
/// ```
class ChatOutboxOfflineBanner extends StatelessWidget {
  /// Creates an offline status banner with plain-language [message].
  const ChatOutboxOfflineBanner({
    required this.message,
    this.detail,
    this.onTryAgain,
    this.isBusy = false,
    this.tryAgainLabel = 'Try again',
    super.key,
  });

  /// Primary plain-language status sentence.
  final String message;

  /// Optional supporting sentence (for example web tab-lifetime honesty or
  /// keystore unavailability).
  final String? detail;

  /// Called when the user taps the try-again action. Omitted when null.
  final VoidCallback? onTryAgain;

  /// Whether a reconnect attempt is currently running.
  final bool isBusy;

  /// Button label for [onTryAgain].
  final String tryAgainLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final detail = this.detail;
    return DecoratedBox(
      key: const ValueKey('chat_outbox_offline_banner'),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
        child: Row(
          children: [
            Icon(
              QuarkIcons.cloud_off_outlined,
              size: 18,
              color: tokens.mutedForeground,
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    message,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: tokens.foreground,
                    ),
                  ),
                  if (detail != null && detail.isNotEmpty) ...[
                    SizedBox(height: tokens.spacingXs),
                    Text(
                      detail,
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.mutedForeground,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (onTryAgain != null) ...[
              SizedBox(width: tokens.spacingSm),
              TextButton(
                key: const ValueKey('chat_outbox_offline_try_again'),
                onPressed: isBusy ? null : onTryAgain,
                style: TextButton.styleFrom(
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                ),
                child: isBusy
                    ? const QuarkLoader(size: 16)
                    : Text(tryAgainLabel),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
