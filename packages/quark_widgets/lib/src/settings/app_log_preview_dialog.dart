import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../core/copy_button.dart';
import '../theme/quark_tokens.dart';

/// Shows a user, in plain words, what their app logs hold before any of it
/// leaves the app (#1822), and lets them save it to a file or copy it.
///
/// [text] is the log exactly as it would be saved: the caller scrubs it
/// first, and this dialog never changes it. The dialog says what kind of
/// thing is in it, what never is, and how big it is, and **Show exactly
/// what's in them** lists every line. With an empty [text] it says there is
/// nothing yet and both actions are disabled.
///
/// Nothing is sent from here: [onSave] and [onCopy] are the only ways out,
/// and each is a choice the user makes on this screen, every time.
///
/// Key prefixes: `app_log_preview_details` on the expander,
/// `app_log_preview_lines` on the list of lines, `app_log_preview_save`,
/// `app_log_preview_close`, and `copy_button` on Copy.
///
/// ```dart
/// AppLogPreviewDialog(
///   text: await log.readForSharing(),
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
    super.key,
  });

  /// The scrubbed log, exactly what Save and Copy hand out.
  final String text;

  /// Saves [text] to a file the user picks.
  final VoidCallback onSave;

  /// Copies the text, however the app copies things.
  final Future<void> Function(String text) onCopy;

  /// Closes the dialog without saving or copying anything.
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
            Text(
              empty
                  ? 'There is nothing in the app logs yet.'
                  : 'Nothing is sent anywhere. You choose who gets them. '
                        'Size: ${_size(utf8.encode(text).length)}.',
            ),
            if (!empty)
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
        FilledButton(
          key: const ValueKey('app_log_preview_save'),
          onPressed: empty ? null : onSave,
          child: const Text('Save to a file'),
        ),
      ],
    );
  }
}
