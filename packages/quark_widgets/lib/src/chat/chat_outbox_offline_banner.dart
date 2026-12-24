import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Clear status banner shown in Chat when the device is offline or durable
/// outbox storage is limited (#3702).
///
/// The app supplies plain-language [message], optional [detail], and optional
/// [pendingLabel] (for example `"2 waiting to send"`) from `Errors`; this
/// widget only renders them and dispatches [onTryAgain].
///
/// Key prefixes: `chat_outbox_offline_banner` on the banner container,
/// `chat_outbox_offline_pending` on the waiting-count pill when [pendingLabel]
/// is set, and `chat_outbox_offline_try_again` on the retry button.
///
/// ```dart
/// ChatOutboxOfflineBanner(
///   message:
///       "Can't reach your Quark. Messages you send will wait until you reconnect.",
///   pendingLabel: '2 waiting to send',
///   onTryAgain: () {},
/// );
/// ```
class ChatOutboxOfflineBanner extends StatelessWidget {
  /// Creates an offline status banner with plain-language [message].
  const ChatOutboxOfflineBanner({
    required this.message,
    this.detail,
    this.pendingLabel,
    this.isOffline = true,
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

  /// Optional plain-language count of messages waiting to send (for example
  /// `"2 waiting to send"`).
  final String? pendingLabel;

  /// Whether the device is offline (uses a subtle warning tint for clear
  /// visibility) versus a storage-only notice (uses the sidebar surface).
  final bool isOffline;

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
    final pendingLabel = this.pendingLabel;
    final iconColor = isOffline ? tokens.warning : tokens.mutedForeground;
    return DecoratedBox(
      key: const ValueKey('chat_outbox_offline_banner'),
      decoration: BoxDecoration(
        color: isOffline
            ? tokens.warning.withValues(alpha: 0.10)
            : tokens.sidebar,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
        child: Row(
          children: [
            Icon(QuarkIcons.cloud_off_outlined, size: 18, color: iconColor),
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
                      fontWeight: FontWeight.w600,
                      color: tokens.foreground,
                    ),
                  ),
                  if (pendingLabel != null && pendingLabel.isNotEmpty) ...[
                    SizedBox(height: tokens.spacingXs),
                    Text(
                      pendingLabel,
                      key: const ValueKey('chat_outbox_offline_pending'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: iconColor,
                      ),
                    ),
                  ],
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
