import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/copy_download.dart' show otherFormatsLabel;
import 'package:quark_icons/quark_icons.dart';

/// What the document editor's More button opens.
///
/// It always offers a download, named for the format it saves in
/// ([downloadLabel], such as "Download as Word"), **Other formats…** under it
/// (#6095), and printing. With [showDocumentDetails] — on
/// a phone, whose bar holds only Find and More (#4228) — it also carries what
/// a wide screen keeps in the bar and the status strip: Save, the auto-save
/// switch, the page brightness switch, the word count, the privacy note and
/// Share.
///
/// The switches follow [autoSave] and [darkPage] while the sheet is open, so
/// flipping one shows the change without closing it. Every other row closes
/// the sheet before it runs.
///
/// Keys: `document_more_save`, `document_more_autosave`,
/// `document_more_dark_page`, `document_more_words`, `document_more_share`,
/// `document_more_download`, `document_more_download_formats` and
/// `document_more_print`.
class DocumentMoreSheet extends StatelessWidget {
  /// Adds the rows a phone moved out of its bar and status strip.
  final bool showDocumentDetails;

  /// Saves now. Null leaves the row out: nothing is being edited.
  final VoidCallback? onSave;

  final ValueListenable<bool> autoSave;
  final ValueChanged<bool> onAutoSaveChanged;

  /// Page brightness, chosen independently of the global theme toggle (#938).
  final ValueListenable<bool> darkPage;
  final VoidCallback onToggleDarkPage;

  final ValueListenable<int> wordCount;

  /// Saves the document to this device as a file other apps open (#5875).
  final VoidCallback onDownload;

  /// What the Download row says: the format [onDownload] saves in.
  final String downloadLabel;

  /// Lists every format the document downloads as, to save in another.
  final VoidCallback onOtherFormats;

  /// Opens the share sheet. Null leaves the row out: the bar has it.
  final VoidCallback? onShare;

  /// Prints the document.
  final VoidCallback onPrint;

  const DocumentMoreSheet({
    required this.showDocumentDetails,
    required this.onSave,
    required this.autoSave,
    required this.onAutoSaveChanged,
    required this.darkPage,
    required this.onToggleDarkPage,
    required this.wordCount,
    required this.onDownload,
    required this.downloadLabel,
    required this.onOtherFormats,
    this.onShare,
    required this.onPrint,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final onSave = this.onSave;
    final onShare = this.onShare;
    void closeThen(VoidCallback action) {
      Navigator.pop(context);
      action();
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showDocumentDetails) ...[
          if (onSave != null)
            ListTile(
              key: const ValueKey('document_more_save'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(QuarkIcons.save),
              title: const Text('Save now'),
              onTap: () => closeThen(onSave),
            ),
          ValueListenableBuilder<bool>(
            valueListenable: autoSave,
            builder: (context, on, _) => SwitchListTile(
              key: const ValueKey('document_more_autosave'),
              contentPadding: EdgeInsets.zero,
              secondary: Icon(
                on
                    ? QuarkIcons.cloud_sync_outlined
                    : QuarkIcons.cloud_off_outlined,
              ),
              title: const Text('Save as I type'),
              value: on,
              onChanged: onAutoSaveChanged,
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: darkPage,
            builder: (context, dark, _) => SwitchListTile(
              key: const ValueKey('document_more_dark_page'),
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(QuarkIcons.dark_mode),
              title: const Text('Dark page'),
              value: dark,
              onChanged: (_) => onToggleDarkPage(),
            ),
          ),
          ValueListenableBuilder<int>(
            valueListenable: wordCount,
            builder: (context, count, _) => ListTile(
              key: const ValueKey('document_more_words'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(QuarkIcons.edit_note),
              title: Text(count == 1 ? '1 word' : '$count words'),
            ),
          ),
          const ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(QuarkIcons.lock_outline),
            title: Text('Private'),
          ),
          const Divider(),
        ],
        if (onShare != null)
          ListTile(
            key: const ValueKey('document_more_share'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(QuarkIcons.share_outlined),
            title: const Text('Share…'),
            onTap: () => closeThen(onShare),
          ),
        ListTile(
          key: const ValueKey('document_more_download'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(QuarkIcons.download_outlined),
          title: Text(downloadLabel),
          onTap: () => closeThen(onDownload),
        ),
        ListTile(
          key: const ValueKey('document_more_download_formats'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(QuarkIcons.more_horiz_rounded),
          title: const Text(otherFormatsLabel),
          onTap: () => closeThen(onOtherFormats),
        ),
        ListTile(
          key: const ValueKey('document_more_print'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(QuarkIcons.print_outlined),
          title: const Text('Print'),
          onTap: () => closeThen(onPrint),
        ),
      ],
    );
  }
}
