import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the dialog to rename a feed subscription, move it into a folder, or
/// configure its notification mode (#3716, #3717).
Future<bool?> showFeedEditDialog(
  BuildContext context, {
  required FeedSubscription feed,
  required List<String> existingFolders,
  required Future<void> Function({
    required String name,
    required String folder,
    required FeedNotifyMode notifyMode,
  })
  onSave,
}) => showDialog<bool>(
  context: context,
  builder: (ctx) => FeedEditDialog(
    feed: feed,
    existingFolders: existingFolders,
    onSave: onSave,
  ),
);

/// Dialog editing a subscription's custom label, folder grouping, and
/// notification mode (#3716, #3717).
class FeedEditDialog extends StatefulWidget {
  /// Creates an edit dialog for [feed].
  const FeedEditDialog({
    required this.feed,
    required this.existingFolders,
    required this.onSave,
    super.key,
  });

  /// Subscription being edited.
  final FeedSubscription feed;

  /// Existing folder names offered as quick-select chips.
  final List<String> existingFolders;

  /// Callback persisting updated `name`, `folder`, and `notifyMode` values.
  final Future<void> Function({
    required String name,
    required String folder,
    required FeedNotifyMode notifyMode,
  })
  onSave;

  @override
  State<FeedEditDialog> createState() => _FeedEditDialogState();
}

class _FeedEditDialogState extends State<FeedEditDialog> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.feed.name,
  );
  late final TextEditingController _folderController = TextEditingController(
    text: widget.feed.folder,
  );
  late FeedNotifyMode _notifyMode = widget.feed.notifyMode;

  bool _saving = false;
  String? _errorMessage;

  @override
  void dispose() {
    _nameController.dispose();
    _folderController.dispose();
    super.dispose();
  }

  String _notifyModeSubtitle(FeedNotifyMode mode) => switch (mode) {
    FeedNotifyMode.off => 'No new-article notifications (default).',
    FeedNotifyMode.all => 'Batched summary after each sync with new articles.',
    FeedNotifyMode.digest => 'Coalesced into a single pending digest notice.',
  };

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _errorMessage = null;
    });
    try {
      await widget.onSave(
        name: _nameController.text.trim(),
        folder: _folderController.text.trim(),
        notifyMode: _notifyMode,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorMessage = Errors.message(e, 'update subscription');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return AlertDialog(
      title: Text('Edit ${widget.feed.displayTitle}'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingMd,
            children: [
              TextField(
                key: const ValueKey('feed_edit_name'),
                controller: _nameController,
                enabled: !_saving,
                decoration: InputDecoration(
                  labelText: 'Custom label',
                  hintText: widget.feed.title.isNotEmpty
                      ? widget.feed.title
                      : widget.feed.url,
                ),
              ),
              TextField(
                key: const ValueKey('feed_edit_folder'),
                controller: _folderController,
                enabled: !_saving,
                decoration: const InputDecoration(
                  labelText: 'Folder (leave blank for unfiled)',
                  hintText: 'e.g. Engineering',
                ),
              ),
              if (widget.existingFolders.isNotEmpty)
                Wrap(
                  spacing: tokens.spacingXs,
                  runSpacing: tokens.spacingXs,
                  children: [
                    for (final folder in widget.existingFolders)
                      ActionChip(
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        label: Text(folder),
                        onPressed: _saving
                            ? null
                            : () => _folderController.text = folder,
                      ),
                  ],
                ),
              Text(
                'Notifications',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: tokens.foreground,
                ),
              ),
              RadioGroup<FeedNotifyMode>(
                groupValue: _notifyMode,
                onChanged: (mode) {
                  if (_saving || mode == null) return;
                  setState(() => _notifyMode = mode);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final mode in FeedNotifyMode.values)
                      RadioListTile<FeedNotifyMode>(
                        key: ValueKey('feed_edit_notify_${mode.apiValue}'),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: mode,
                        enabled: !_saving,
                        title: Text(mode.label),
                        subtitle: Text(_notifyModeSubtitle(mode)),
                      ),
                  ],
                ),
              ),
              if (_errorMessage != null)
                Text(
                  _errorMessage!,
                  key: const ValueKey('feed_edit_error'),
                  style: TextStyle(fontSize: 13, color: tokens.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('feed_edit_cancel'),
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          style: TextButton.styleFrom(
            minimumSize: const Size(
              kMinInteractiveDimension,
              kMinInteractiveDimension,
            ),
          ),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('feed_edit_save'),
          onPressed: _saving ? null : _submit,
          style: FilledButton.styleFrom(
            minimumSize: const Size(
              kMinInteractiveDimension,
              kMinInteractiveDimension,
            ),
          ),
          child: _saving ? const QuarkLoader(size: 18) : const Text('Save'),
        ),
      ],
    );
  }
}
