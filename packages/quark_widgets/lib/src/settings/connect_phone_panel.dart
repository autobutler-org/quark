import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../core/quark_qr_code.dart';
import '../theme/quark_tokens.dart';

/// The browser's side of connecting a phone (#2345): a QR code the phone's
/// camera scans to add this Quark to the Quark app and sign in, how to scan
/// it, and how long it lasts.
///
/// The code signs whoever scans it in as the person showing it, so the copy
/// says to show it only to their own phone. It lasts a couple of minutes:
/// once [remaining] reaches zero the code is taken away and **Show a new
/// code** asks for another.
///
/// When [onInstallWithObtainium] or [onDownloadAndroidApk] is provided,
/// secondary install actions appear beneath the numbered steps so Android
/// users without Google Play can add Quark in Obtainium or download the APK.
///
/// Every state is an input. While [isLoading] with no [link] it shows a
/// loader; with an [error] (written by the app) it shows that and a button to
/// try again; otherwise it shows the code of [link].
///
/// Key prefixes: `connect_phone_obtainium` on **Add to Obtainium**,
/// `connect_phone_android_apk` on **Download Android APK**,
/// `connect_phone_qr` on the code, `connect_phone_new_code` on the button
/// that asks for another, `connect_phone_remaining` on the time left.
///
/// ```dart
/// ConnectPhonePanel(
///   link: controller.link,
///   remaining: controller.remaining,
///   isLoading: controller.isLoading,
///   error: controller.error == null
///       ? null
///       : Errors.message(controller.error, 'make a code'),
///   onNewCode: controller.load,
///   onInstallWithObtainium: openObtainium,
///   onDownloadAndroidApk: openAndroidApk,
/// );
/// ```
class ConnectPhonePanel extends StatelessWidget {
  /// Creates the panel.
  const ConnectPhonePanel({
    required this.onNewCode,
    this.link,
    this.remaining,
    this.isLoading = false,
    this.error,
    this.onInstallWithObtainium,
    this.onDownloadAndroidApk,
    super.key,
  });

  /// What the QR code holds, null until one has been made.
  final String? link;

  /// How long the code has left; [Duration.zero] once it has run out. Null
  /// says nothing about time.
  final Duration? remaining;

  /// Whether a code is on its way.
  final bool isLoading;

  /// Why no code could be made, written by the app; null when nothing failed.
  final String? error;

  /// Asks for a new code, after one ran out or failed.
  final VoidCallback onNewCode;

  /// Opens Obtainium's import link for the Quark Android app. Null hides the
  /// button.
  final VoidCallback? onInstallWithObtainium;

  /// Opens the direct Android APK download page. Null hides the button.
  final VoidCallback? onDownloadAndroidApk;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final expired = remaining == Duration.zero;
    final showCode = link != null && !expired && error == null;
    final gap = SizedBox(height: tokens.spacingMd);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Connect a phone', style: theme.textTheme.titleMedium),
            SizedBox(height: tokens.spacingSm),
            const Text(
              '1. Install Quark on your phone.\n'
              '2. Scan this QR code.\n'
              '3. Tap the link to sign in.',
            ),
            if (onInstallWithObtainium != null ||
                onDownloadAndroidApk != null) ...[
              SizedBox(height: tokens.spacingSm),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  if (onInstallWithObtainium != null)
                    OutlinedButton.icon(
                      key: const ValueKey('connect_phone_obtainium'),
                      onPressed: onInstallWithObtainium,
                      icon: const Icon(QuarkIcons.open_in_new, size: 16),
                      label: const Text('Add to Obtainium'),
                    ),
                  if (onDownloadAndroidApk != null)
                    OutlinedButton.icon(
                      key: const ValueKey('connect_phone_android_apk'),
                      onPressed: onDownloadAndroidApk,
                      icon: const Icon(QuarkIcons.download_outlined, size: 16),
                      label: const Text('Download Android APK'),
                    ),
                ],
              ),
            ],
            gap,
            Center(
              child: showCode
                  ? QuarkQrCode(
                      key: const ValueKey('connect_phone_qr'),
                      data: link!,
                      semanticLabel: 'Code for your phone’s camera',
                    )
                  : SizedBox.square(
                      dimension: 240,
                      child: Center(
                        child: isLoading
                            ? const QuarkLoader(size: 32)
                            : Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    error != null
                                        ? QuarkIcons.error_outline
                                        : QuarkIcons.qr_code,
                                    size: 48,
                                    color: tokens.mutedForeground,
                                  ),
                                  SizedBox(height: tokens.spacingSm),
                                  Text(
                                    error ?? 'This code has run out.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: error != null
                                          ? tokens.error
                                          : tokens.mutedForeground,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
            ),
            if (showCode && remaining != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                'Works once, for ${_clock(remaining!)} more.',
                key: const ValueKey('connect_phone_remaining'),
                textAlign: TextAlign.center,
                style: TextStyle(color: tokens.mutedForeground),
              ),
            ],
            if (!showCode && !isLoading) ...[
              gap,
              Center(
                child: FilledButton(
                  key: const ValueKey('connect_phone_new_code'),
                  onPressed: onNewCode,
                  child: const Text('Show a new code'),
                ),
              ),
            ],
            gap,
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(QuarkIcons.lock_outline, color: tokens.mutedForeground),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Text(
                    'Only scan with your own phone — signs in as you.',
                    style: TextStyle(color: tokens.mutedForeground),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// [d] as minutes and seconds, `1:05`.
  static String _clock(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}
