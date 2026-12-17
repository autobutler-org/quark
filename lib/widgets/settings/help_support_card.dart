import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/services/file_save.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/app_log_config.dart';
import 'package:quark/utils/app_log_share.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// The card in Settings that points at the support page and the bug tracker,
/// and lets the user send, save or copy this device's app logs for a report.
///
/// Both links open in the platform browser rather than in the app, since
/// neither is a Quark screen. **View app logs**, `help_app_logs`, opens an
/// [AppLogPreviewDialog] over the scrubbed log (#1822, #4927): nothing leaves
/// the app until the user picks Send to support, Save or Copy there. Send to
/// support opens the system share menu where file sharing is supported
/// ([canShareAppLogs]), and is hidden on Linux. The whole button is absent
/// where no log is kept (the web).
class HelpSupportCard extends StatelessWidget {
  /// Creates the card. [log] is the app log to show, [saveFile] writes it out,
  /// [shareLogs] hands it to the system share menu, and [canShareLogs] says
  /// whether file sharing is available; a test passes its own.
  const HelpSupportCard({
    super.key,
    this.log,
    this.saveFile,
    this.shareLogs,
    this.canShareLogs,
  });

  /// The log **View app logs** reads. Null means [AppLog.instance].
  final AppLog? log;

  /// Saves the bytes under a file name and returns where they landed, or
  /// null when the user canceled. Null means [saveBytesThroughDialog].
  final Future<String?> Function(Uint8List bytes, String fileName)? saveFile;

  /// Shares the scrubbed log text through the system share menu, anchored at
  /// `origin` on an iPad. Null means [shareAppLogs].
  final Future<void> Function(String text, Rect origin)? shareLogs;

  /// Whether **Send to support** is offered in the preview. Null means
  /// [canShareAppLogs].
  final bool? canShareLogs;

  /// Where Quark's help lives, in the browser.
  static const supportUrl = 'https://quark.autobutler.org/support';
  static const _bugUrl =
      'https://github.com/autobutler-org/quark/issues/new?template=bug.yaml';

  Future<void> _openLogs(BuildContext context, AppLog log) async {
    final text = await log.readForSharing();
    if (!context.mounted) return;
    final allowSend = canShareLogs ?? canShareAppLogs;
    final choice = await showDialog<({bool send, Rect origin})>(
      context: context,
      builder: (dialogContext) => AppLogPreviewDialog(
        text: text,
        supportAddress: AppLogConfig.supportEmail,
        onSend: allowSend
            ? (origin) =>
                  Navigator.of(dialogContext).pop((send: true, origin: origin))
            : null,
        onSave: () =>
            Navigator.of(dialogContext).pop((send: false, origin: Rect.zero)),
        onCopy: (text) =>
            copyToClipboard(dialogContext, text, message: 'App logs copied'),
        onClose: () => Navigator.of(dialogContext).pop(),
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice.send) {
      try {
        await (shareLogs != null
            ? shareLogs!(text, choice.origin)
            : shareAppLogs(text, origin: choice.origin));
      } catch (e) {
        if (context.mounted) {
          showMessage(context, Errors.message(e, 'send the app logs'));
        }
      }
      return;
    }
    try {
      final saved = await (saveFile ?? saveBytesThroughDialog)(
        utf8.encode(text),
        AppLogConfig.exportFileName,
      );
      if (saved != null && context.mounted) {
        showMessage(context, 'App logs saved');
      }
    } catch (e) {
      if (context.mounted) {
        showMessage(context, Errors.message(e, 'save the app logs'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final log = this.log ?? AppLog.instance;
    final tokens = QuarkTokens.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Need help or found a bug?',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            SizedBox(height: tokens.spacingSm),
            OutlinedButton.icon(
              onPressed: () => launchUrl(
                Uri.parse(supportUrl),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(QuarkIcons.help_outline, size: 16),
              label: const Text('Visit support page'),
            ),
            SizedBox(height: tokens.spacingSm),
            OutlinedButton.icon(
              onPressed: () => launchUrl(
                Uri.parse(_bugUrl),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(QuarkIcons.bug_report_outlined, size: 16),
              label: const Text('Report an issue'),
            ),
            if (log.persists) ...[
              SizedBox(height: tokens.spacingSm),
              OutlinedButton.icon(
                key: const ValueKey('help_app_logs'),
                onPressed: () => _openLogs(context, log),
                icon: const Icon(QuarkIcons.description_outlined, size: 16),
                label: const Text('View app logs'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
