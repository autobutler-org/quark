import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../core/copy_button.dart';
import '../theme/quark_tokens.dart';

/// Shows a user, in plain words, what their app logs hold before any of it
/// leaves the app (#1822, #4927), and lets them send it to support, save it
/// to a file, or copy it.
///
/// [text] is the log exactly as it would be sent or saved: the caller scrubs
/// it first, and this dialog never changes it. The dialog says what kind of
/// thing is in it, what never is, where it goes and who can read it, and how
/// big it is, and **Show exactly what's in them** lists every line. With an
/// empty [text] it says there is nothing yet and the actions are disabled.
///
/// Nothing leaves the app until the user picks an action on this screen, every
/// time. Pass [onSend] on platforms with a file share sheet to show **Send to
/// support**, which passes the button's global bounds for anchoring an iPad
/// share popover. Omit [onSend] where file sharing is unavailable (such as
/// Linux) to hide **Send to support** and point the user at **Save to a file**
/// and **Copy** instead.
///
/// Key prefixes: `app_log_preview_details` on the expander,
/// `app_log_preview_lines` on the list of lines, `app_log_preview_send` on
/// Send to support, `app_log_preview_save` on Save to a file,
/// `app_log_preview_close` on Close, and `copy_button` on Copy.
///
/// ```dart
/// AppLogPreviewDialog(
///   text: await log.readForSharing(),
///   supportAddress: 'support@autobutler.org',
///   onSend: (origin) => shareLogs(text, origin),
///   onSave: () => saveToFile(text),
///   onCopy: (text) => clipboard.write(text),
///   onClose: () => Navigator.of(context).pop(),
/// );
/// ```
class AppLogPreviewDialog extends StatelessWidget {
  /// Creates the preview of [text].
  const AppLogPreviewDialog({
    required this.text,
    required this.onSave,
    required this.onCopy,
    required this.onClose,
    this.onSend,
    this.supportAddress,
    super.key,
  });

  /// The scrubbed log, exactly what Send, Save and Copy hand out.
  final String text;

  /// Hands [text] to the system share menu so the user can send it to support.
  /// Receives the button's global bounds for iPad popover anchoring. Null on
  /// platforms without file sharing, which hides **Send to support**.
  final ValueChanged<Rect>? onSend;

  /// Support address named in plain words in the preview (for example
  /// `support@autobutler.org`).
  final String? supportAddress;

  /// Saves [text] to a file the user picks.
  final VoidCallback onSave;

  /// Copies the text, however the app copies things.
  final Future<void> Function(String text) onCopy;

  /// Closes the dialog without sending, saving or copying anything.
  final VoidCallback onClose;

  /// [bytes] as a size a non-technical reader can picture.
  static String _size(int bytes) =>
      bytes < 1024 ? 'less than 1 KB' : 'about ${(bytes / 1024).round()} KB';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final lines = const LineSplitter().convert(text);
    final empty = lines.isEmpty;
    final onSend = this.onSend;
    final target = supportAddress == null || supportAddress!.isEmpty
        ? null
        : supportAddress!;
    final whereTheyGo = onSend != null
        ? 'Nothing is sent until you choose. Send to support opens your '
              "device's share menu so you can send the log file with your own "
              'email or messaging app'
              '${target == null ? '' : ', for example to $target'}. '
              'Only the people you send it to can read it.'
        : 'Nothing is sent anywhere. Only the people you send them to can '
              'read them. Use Save to a file or Copy below to '
              '${target == null ? 'share them with support' : 'send them to $target'}.';
    const included = [
      'When the app started, and how long it took',
      'Problems the app ran into',
      'The address of your Quark',
    ];
    const excluded = [
      'Passwords or sign-in codes',
      'The names of your files and folders',
      'Your messages, or anything else you wrote',
    ];
    return AlertDialog(
      scrollable: true,
      title: const Text('Your app logs'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'App logs are a record of what this app did on this device. '
              'Someone helping you with a problem can read them to see what '
              'went wrong.',
            ),
            SizedBox(height: tokens.spacingMd),
            Text('What they include', style: theme.textTheme.titleSmall),
            for (final item in included) Text('• $item'),
            SizedBox(height: tokens.spacingMd),
            Text('What they never include', style: theme.textTheme.titleSmall),
            for (final item in excluded) Text('• $item'),
            SizedBox(height: tokens.spacingMd),
            if (empty)
              const Text('There is nothing in the app logs yet.')
            else ...[
              Text('Where they go', style: theme.textTheme.titleSmall),
              Text(whereTheyGo),
              SizedBox(height: tokens.spacingSm),
              Text('Size: ${_size(utf8.encode(text).length)}.'),
              ExpansionTile(
                key: const ValueKey('app_log_preview_details'),
                tilePadding: EdgeInsets.zero,
                title: const Text("Show exactly what's in them"),
                children: [
                  SizedBox(
                    height: 240,
                    child: ListView.builder(
                      key: const ValueKey('app_log_preview_lines'),
                      itemCount: lines.length,
                      itemBuilder: (context, i) => Text(
                        lines[i],
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('app_log_preview_close'),
          onPressed: onClose,
          child: const Text('Close'),
        ),
        CopyButton(
          text: text,
          onCopy: onCopy,
          label: 'Copy',
          variant: CopyButtonVariant.outlined,
          unavailableReason: empty ? 'There is nothing to copy yet' : null,
        ),
        if (onSend == null)
          FilledButton(
            key: const ValueKey('app_log_preview_save'),
            onPressed: empty ? null : onSave,
            child: const Text('Save to a file'),
          )
        else ...[
          OutlinedButton(
            key: const ValueKey('app_log_preview_save'),
            onPressed: empty ? null : onSave,
            child: const Text('Save to a file'),
          ),
          Builder(
            builder: (buttonContext) => FilledButton(
              key: const ValueKey('app_log_preview_send'),
              onPressed: empty
                  ? null
                  : () {
                      final box = buttonContext.findRenderObject();
                      onSend(
                        box is RenderBox && box.hasSize
                            ? box.localToGlobal(Offset.zero) & box.size
                            : Rect.zero,
                      );
                    },
              child: const Text('Send to support'),
            ),
          ),
        ],
      ],
    );
  }
}
