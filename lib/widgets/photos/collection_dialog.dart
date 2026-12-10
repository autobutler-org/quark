import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What [CollectionDialog] was saved with: a preset to start, or a name and
/// rules.
class CollectionDialogResult {
  /// Creates the result.
  const CollectionDialogResult({
    this.preset,
    this.name = '',
    this.rules = const CollectionRules(),
  });

  /// The preset picked, `screenshots` or `documents`, or null.
  final String? preset;

  /// The collection's name, for a new one without a preset.
  final String name;

  /// The rules, when [preset] is null.
  final CollectionRules rules;
}

/// Makes a rule-based collection (#3570), or edits one's rules: the
/// package's [CollectionRulesForm] in a dialog, with a name field and the two
/// ready-made presets for a new one, and the photos taken out of it by hand
/// for one being edited.
///
/// App-coupled: the caller supplies [pickFolder], which browses the Quark,
/// [tags], the account's own tags for the tag rule, and, for an existing collection, [loadExclusions] and [onRestore]. It pops
/// with a [CollectionDialogResult], or null when canceled.
///
/// Keys: `collection_preset_screenshots` and `collection_preset_documents`
/// on the presets, `collection_name` on the name field, `collection_save`
/// and `collection_cancel`, and the form's and the list's own.
class CollectionDialog extends StatefulWidget {
  /// Creates the dialog; [initial] null makes a new collection.
  const CollectionDialog({
    this.initial,
    this.pickFolder,
    this.loadExclusions,
    this.onRestore,
    this.isNameTaken,
    this.tags = const [],
    super.key,
  });

  /// Shows the dialog and answers with what it was saved with.
  static Future<CollectionDialogResult?> show(
    BuildContext context, {
    CollectionRules? initial,
    Future<CollectionFolder?> Function()? pickFolder,
    Future<List<CollectionExclusion>> Function()? loadExclusions,
    Future<void> Function(CollectionExclusion photo)? onRestore,
    bool Function(String name)? isNameTaken,
    List<PhotoTagItem> tags = const [],
  }) => showDialog<CollectionDialogResult>(
    context: context,
    builder: (_) => CollectionDialog(
      initial: initial,
      pickFolder: pickFolder,
      loadExclusions: loadExclusions,
      onRestore: onRestore,
      isNameTaken: isNameTaken,
      tags: tags,
    ),
  );

  /// The rules being edited, or null for a new collection.
  final CollectionRules? initial;

  /// Asks for a folder to add. Null leaves "Add folder" out.
  final Future<CollectionFolder?> Function()? pickFolder;

  /// Lists the photos taken out of the collection being edited.
  final Future<List<CollectionExclusion>> Function()? loadExclusions;

  /// Puts a photo taken out back in.
  final Future<void> Function(CollectionExclusion photo)? onRestore;

  /// Whether another album at the top already has the trimmed name.
  final bool Function(String name)? isNameTaken;

  /// The account's own tags, offered by the form's tag rule (#4541).
  final List<PhotoTagItem> tags;

  @override
  State<CollectionDialog> createState() => _CollectionDialogState();
}

class _CollectionDialogState extends State<CollectionDialog> {
  late CollectionRulesValue _rules =
      widget.initial?.toValue() ?? const CollectionRulesValue();
  final TextEditingController _name = TextEditingController();
  String? _error;
  List<CollectionExclusion> _excluded = const [];
  bool _excludedLoading = false;
  String? _excludedError;

  bool get _isNew => widget.initial == null;

  @override
  void initState() {
    super.initState();
    if (widget.loadExclusions != null) unawaited(_loadExcluded());
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _loadExcluded() async {
    setState(() => _excludedLoading = true);
    try {
      final photos = await widget.loadExclusions!();
      if (mounted) setState(() => _excluded = photos);
    } catch (e) {
      if (mounted) {
        setState(
          () => _excludedError = Errors.message(e, 'load the photos taken out'),
        );
      }
    }
    if (mounted) setState(() => _excludedLoading = false);
  }

  Future<void> _restore(String id) async {
    final photo = _excluded.firstWhere((p) => p.id == id);
    try {
      await widget.onRestore?.call(photo);
      if (mounted) {
        setState(() => _excluded = [..._excluded]..remove(photo));
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _excludedError = Errors.message(e, 'put the photo back'),
        );
      }
    }
  }

  Future<void> _addFolder() async {
    final folder = await widget.pickFolder?.call();
    if (folder == null || !mounted || _rules.folders.contains(folder)) return;
    setState(
      () => _rules = _rules.copyWith(folders: [..._rules.folders, folder]),
    );
  }

  void _save() {
    final name = _name.text.trim();
    final String? problem;
    if (_isNew && name.isEmpty) {
      problem = Errors.collectionNeedsName;
    } else if (_isNew && name.contains('/')) {
      problem = Errors.albumNameHasSlash;
    } else if (_isNew && (widget.isNameTaken?.call(name) ?? false)) {
      problem = Errors.albumNameTaken;
    } else if (_rules.isEmpty) {
      problem = Errors.collectionNeedsRule;
    } else {
      problem = null;
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.of(
      context,
    ).pop(CollectionDialogResult(name: name, rules: _rules.toRules()));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    void preset(String name) =>
        Navigator.of(context).pop(CollectionDialogResult(preset: name));
    return AlertDialog(
      title: Text(_isNew ? 'New collection' : 'Edit rules'),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'A collection shows the photos that match its rules. Photos '
              'are never copied or moved, and only photos you can open '
              'appear.',
              style: TextStyle(color: tokens.mutedForeground),
            ),
            if (_isNew) ...[
              SizedBox(height: tokens.spacingMd),
              Text(
                'Start from a ready-made one',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              SizedBox(height: tokens.spacingSm),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  OutlinedButton(
                    key: const ValueKey('collection_preset_screenshots'),
                    onPressed: () => preset('screenshots'),
                    child: const Text('Screenshots'),
                  ),
                  OutlinedButton(
                    key: const ValueKey('collection_preset_documents'),
                    onPressed: () => preset('documents'),
                    child: const Text('Documents'),
                  ),
                ],
              ),
              SizedBox(height: tokens.spacingMd),
              Text(
                'Or write your own',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              TextField(
                key: const ValueKey('collection_name'),
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
            ],
            SizedBox(height: tokens.spacingMd),
            CollectionRulesForm(
              value: _rules,
              error: _error,
              onChanged: (next) => setState(() {
                _rules = next;
                _error = null;
              }),
              onAddFolder: widget.pickFolder == null ? null : _addFolder,
              tags: widget.tags,
            ),
            if (widget.loadExclusions != null) ...[
              SizedBox(height: tokens.spacingMd),
              CollectionExclusionList(
                photos: [
                  for (final photo in _excluded)
                    CollectionExclusionItem(
                      id: photo.id,
                      name: photo.relPath.split('/').last,
                      folder: photo.relPath.contains('/')
                          ? photo.relPath.substring(
                              0,
                              photo.relPath.lastIndexOf('/'),
                            )
                          : '',
                    ),
                ],
                isLoading: _excludedLoading,
                error: _excludedError,
                onRestore: (id) => unawaited(_restore(id)),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('collection_cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('collection_save'),
          onPressed: _save,
          child: Text(_isNew ? 'Create' : 'Save'),
        ),
      ],
    );
  }
}
