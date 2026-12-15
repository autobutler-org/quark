import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/feeds/feed_opml_item_row.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Selected OPML file name and raw bytes returned by a file picker (#3718).
typedef PickedOpmlFile = ({String name, Uint8List bytes});

/// Prompts the user to pick an `.opml` or `.xml` file using `file_picker`
/// without `dart:io`, returning null if canceled (#3718).
Future<PickedOpmlFile?> pickOpmlFile() async {
  final files = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['opml', 'xml'],
  );
  final file = files.firstOrNull;
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  final name = file.name.trim().isEmpty
      ? 'subscriptions.opml'
      : file.name.trim();
  return (name: name, bytes: bytes);
}

/// Opens the multi-step OPML import dialog (pick -> preview -> result) (#3718).
Future<OpmlImportResult?> showFeedOpmlImportDialog(
  BuildContext context, {
  required Future<OpmlPreviewResult> Function(Uint8List bytes) onPreview,
  required Future<OpmlImportResult> Function(Uint8List bytes) onImport,
  Future<PickedOpmlFile?> Function() onPickFile = pickOpmlFile,
}) => showDialog<OpmlImportResult>(
  context: context,
  builder: (ctx) => FeedOpmlImportDialog(
    onPreview: onPreview,
    onImport: onImport,
    onPickFile: onPickFile,
  ),
);

/// Dialog guiding the user through picking an `.opml`/`.xml` file, reviewing
/// parsed folders, duplicates, and validation failures, and committing the
/// partial-failure-safe OPML import (#3718).
class FeedOpmlImportDialog extends StatefulWidget {
  /// Creates an OPML import dialog.
  const FeedOpmlImportDialog({
    required this.onPreview,
    required this.onImport,
    this.onPickFile = pickOpmlFile,
    super.key,
  });

  /// Calls Quark's non-mutating OPML preview endpoint.
  final Future<OpmlPreviewResult> Function(Uint8List bytes) onPreview;

  /// Calls Quark's OPML import endpoint.
  final Future<OpmlImportResult> Function(Uint8List bytes) onImport;

  /// File picker callback returning an OPML file name and bytes.
  final Future<PickedOpmlFile?> Function() onPickFile;

  @override
  State<FeedOpmlImportDialog> createState() => _FeedOpmlImportDialogState();
}

typedef _GroupedOutlineRow = ({String? folderHeader, OpmlImportItem? item});

List<_GroupedOutlineRow> _groupOutlineItems(List<OpmlImportItem> items) {
  if (items.isEmpty) return const [];
  final byFolder = <String, List<OpmlImportItem>>{};
  for (final item in items) {
    byFolder.putIfAbsent(item.folder, () => []).add(item);
  }
  final folders =
      byFolder.keys.where((f) => f.isNotEmpty).toList(growable: false)
        ..sort((a, b) {
          final c = a.toLowerCase().compareTo(b.toLowerCase());
          return c != 0 ? c : a.compareTo(b);
        });
  final rows = <_GroupedOutlineRow>[];
  for (final folder in folders) {
    rows.add((folderHeader: folder, item: null));
    for (final item in byFolder[folder]!) {
      rows.add((folderHeader: null, item: item));
    }
  }
  final unfiled = byFolder[''];
  if (unfiled != null && unfiled.isNotEmpty) {
    rows.add((folderHeader: 'Unfiled', item: null));
    for (final item in unfiled) {
      rows.add((folderHeader: null, item: item));
    }
  }
  return rows;
}

class _FeedOpmlImportDialogState extends State<FeedOpmlImportDialog> {
  PickedOpmlFile? _pickedFile;
  OpmlPreviewResult? _preview;
  OpmlImportResult? _result;
  bool _busy = false;
  String? _errorMessage;

  Future<void> _pickAndPreview() async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      final picked = await widget.onPickFile();
      if (!mounted) return;
      if (picked == null) {
        setState(() => _busy = false);
        return;
      }
      final preview = await widget.onPreview(picked.bytes);
      if (!mounted) return;
      setState(() {
        _pickedFile = picked;
        _preview = preview;
        _result = null;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorMessage = Errors.message(e, 'preview OPML file');
      });
    }
  }

  Future<void> _commitImport() async {
    final picked = _pickedFile;
    if (picked == null) return;
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      final result = await widget.onImport(picked.bytes);
      if (!mounted) return;
      setState(() {
        _result = result;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorMessage = Errors.message(e, 'import OPML subscriptions');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final preview = _preview;
    final result = _result;
    final rows = result != null
        ? _groupOutlineItems(result.items)
        : preview != null
        ? _groupOutlineItems(preview.items)
        : const <_GroupedOutlineRow>[];

    final titleText = result != null
        ? 'OPML import complete'
        : preview != null
        ? 'Review OPML import'
        : 'Import OPML subscriptions';

    return AlertDialog(
      title: Text(titleText),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingMd,
            children: [
              if (preview == null && result == null) ...[
                Text(
                  'Choose an .opml or .xml subscription export from another '
                  'reader. Quark previews folders, duplicates, and invalid '
                  'URLs before adding subscriptions.',
                  style: TextStyle(
                    fontSize: 13,
                    color: tokens.secondaryForeground,
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    key: const ValueKey('feed_opml_pick_file'),
                    onPressed: _busy ? null : _pickAndPreview,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(
                        kMinInteractiveDimension,
                        kMinInteractiveDimension,
                      ),
                    ),
                    icon: _busy
                        ? const QuarkLoader(size: 18)
                        : const Icon(QuarkIcons.import_file, size: 18),
                    label: Text(_busy ? 'Reading…' : 'Choose OPML file'),
                  ),
                ),
              ],
              if (preview != null && result == null) ...[
                Wrap(
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingXs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: tokens.spacingXs,
                      children: [
                        Icon(
                          QuarkIcons.description_outlined,
                          size: 16,
                          color: tokens.secondaryForeground,
                        ),
                        Flexible(
                          child: Text(
                            _pickedFile?.name ?? 'subscriptions.opml',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: tokens.foreground,
                            ),
                          ),
                        ),
                      ],
                    ),
                    TextButton(
                      key: const ValueKey('feed_opml_change_file'),
                      onPressed: _busy ? null : _pickAndPreview,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(
                          kMinInteractiveDimension,
                          kMinInteractiveDimension,
                        ),
                      ),
                      child: const Text('Choose another file'),
                    ),
                  ],
                ),
                Wrap(
                  key: const ValueKey('feed_opml_preview_summary'),
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingXs,
                  children: [
                    QuarkTintBadge(
                      label: 'Will add: ${preview.toAdd}',
                      color: tokens.primary,
                    ),
                    QuarkTintBadge(
                      label: 'Duplicates (skipped): ${preview.duplicates}',
                      color: tokens.secondaryForeground,
                    ),
                    QuarkTintBadge(
                      label: 'Invalid / failed: ${preview.failed}',
                      color: preview.failed > 0
                          ? tokens.error
                          : tokens.secondaryForeground,
                    ),
                  ],
                ),
                if (preview.total == 0)
                  Text(
                    'No feed subscriptions were found in this OPML file.',
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.secondaryForeground,
                    ),
                  ),
              ],
              if (result != null) ...[
                Wrap(
                  key: const ValueKey('feed_opml_result_summary'),
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingXs,
                  children: [
                    QuarkTintBadge(
                      label: 'Added: ${result.added}',
                      color: tokens.primary,
                    ),
                    QuarkTintBadge(
                      label: 'Duplicates skipped: ${result.duplicates}',
                      color: tokens.secondaryForeground,
                    ),
                    QuarkTintBadge(
                      label: 'Failed: ${result.failed}',
                      color: result.failed > 0
                          ? tokens.error
                          : tokens.secondaryForeground,
                    ),
                  ],
                ),
                if (result.added > 0)
                  Text(
                    'New subscriptions are scheduled to sync gradually in the '
                    'background.',
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.secondaryForeground,
                    ),
                  ),
              ],
              if (rows.isNotEmpty)
                Container(
                  height: 240,
                  width: 480,
                  padding: EdgeInsets.all(tokens.spacingSm),
                  decoration: BoxDecoration(
                    color: tokens.sidebar,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(color: tokens.border),
                  ),
                  child: ListView.builder(
                    key: const ValueKey('feed_opml_outline_list'),
                    itemCount: rows.length,
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      if (row.folderHeader != null) {
                        return Padding(
                          padding: EdgeInsets.only(
                            top: index == 0 ? 0 : tokens.spacingSm,
                            bottom: tokens.spacingXs,
                          ),
                          child: Row(
                            spacing: tokens.spacingXs,
                            children: [
                              Icon(
                                QuarkIcons.folder,
                                size: 15,
                                color: tokens.secondaryForeground,
                              ),
                              Expanded(
                                child: Text(
                                  row.folderHeader!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.secondaryForeground,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      return FeedOpmlItemRow(item: row.item!);
                    },
                  ),
                ),
              if (_errorMessage != null)
                Text(
                  _errorMessage!,
                  key: const ValueKey('feed_opml_error'),
                  style: TextStyle(fontSize: 13, color: tokens.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (result == null) ...[
          TextButton(
            key: const ValueKey('feed_opml_cancel'),
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(
              minimumSize: const Size(
                kMinInteractiveDimension,
                kMinInteractiveDimension,
              ),
            ),
            child: const Text('Cancel'),
          ),
          if (preview != null)
            FilledButton(
              key: const ValueKey('feed_opml_confirm'),
              onPressed: _busy || preview.toAdd == 0 ? null : _commitImport,
              style: FilledButton.styleFrom(
                minimumSize: const Size(
                  kMinInteractiveDimension,
                  kMinInteractiveDimension,
                ),
              ),
              child: _busy
                  ? const QuarkLoader(size: 18)
                  : Text('Import (${preview.toAdd})'),
            ),
        ] else
          FilledButton(
            key: const ValueKey('feed_opml_done'),
            onPressed: () => Navigator.of(context).pop(result),
            style: FilledButton.styleFrom(
              minimumSize: const Size(
                kMinInteractiveDimension,
                kMinInteractiveDimension,
              ),
            ),
            child: const Text('Done'),
          ),
      ],
    );
  }
}
