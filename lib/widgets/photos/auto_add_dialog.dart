import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/auto_add_rule.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What [AutoAddDialog] was closed with: a rule to save, or the rule
/// removed.
class AutoAddDialogResult {
  /// Creates the result.
  const AutoAddDialogResult({this.rule, this.paused = false});

  /// The rule to save, or null to remove the album's rule.
  final AutoAddRule? rule;

  /// Whether the saved rule is paused.
  final bool paused;
}

/// Sets, pauses or removes the rule an ordinary album fills itself by
/// (#3568): the package's [AutoAddRuleForm] in a dialog, with the rule's log,
/// [AutoAddLogList], and the photos taken out of the album, which the rule
/// does not put back, in a [CollectionExclusionList].
///
/// App-coupled: the caller supplies [pickFolder], which browses the Quark,
/// [tags], the names of the account's own photo tags (#4568), and, for an
/// album that has a rule, [loadLog], [loadExclusions] and
/// [onRestore]. It pops with an [AutoAddDialogResult], or null when
/// canceled.
///
/// Keys: `auto_add_save`, `auto_add_remove` and `auto_add_cancel` on the
/// buttons, and the form's and the lists' own.
class AutoAddDialog extends StatefulWidget {
  /// Creates the dialog; [initial] null sets a rule on an album without one.
  const AutoAddDialog({
    this.initial,
    this.initialPaused = false,
    this.pickFolder,
    this.tags = const [],
    this.tagsError,
    this.loadLog,
    this.loadExclusions,
    this.onRestore,
    super.key,
  });

  /// Shows the dialog and answers with what it was closed with.
  static Future<AutoAddDialogResult?> show(
    BuildContext context, {
    AutoAddRule? initial,
    bool initialPaused = false,
    Future<CollectionFolder?> Function()? pickFolder,
    List<String> tags = const [],
    String? tagsError,
    Future<List<PhotoAlbumItem>> Function()? loadLog,
    Future<List<CollectionExclusion>> Function()? loadExclusions,
    Future<void> Function(CollectionExclusion photo)? onRestore,
  }) => showDialog<AutoAddDialogResult>(
    context: context,
    builder: (_) => AutoAddDialog(
      initial: initial,
      initialPaused: initialPaused,
      pickFolder: pickFolder,
      tags: tags,
      tagsError: tagsError,
      loadLog: loadLog,
      loadExclusions: loadExclusions,
      onRestore: onRestore,
    ),
  );

  /// The album's rule, or null for an album without one.
  final AutoAddRule? initial;

  /// Whether [initial] is paused.
  final bool initialPaused;

  /// Asks for a folder or drive to add. Null leaves "Add folder" out.
  final Future<CollectionFolder?> Function()? pickFolder;

  /// Names of the account's own photo tags, to choose the rule's from.
  final List<String> tags;

  /// Why [tags] could not be loaded, or null.
  final String? tagsError;

  /// Lists the photos the rule added.
  final Future<List<PhotoAlbumItem>> Function()? loadLog;

  /// Lists the photos taken out of the album.
  final Future<List<CollectionExclusion>> Function()? loadExclusions;

  /// Lets the rule add a photo taken out again.
  final Future<void> Function(CollectionExclusion photo)? onRestore;

  @override
  State<AutoAddDialog> createState() => _AutoAddDialogState();
}

class _AutoAddDialogState extends State<AutoAddDialog> {
  late AutoAddRuleValue _rule = AutoAddRuleValue(
    from: widget.initial?.from,
    to: widget.initial?.to,
    folders: [
      for (final f in widget.initial?.folders ?? const <PhotoFolderRule>[])
        f.toCollectionFolder(),
    ],
    tags: widget.initial?.tags ?? const [],
    paused: widget.initialPaused,
  );
  String? _error;
  List<PhotoAlbumItem> _log = const [];
  bool _logLoading = false;
  String? _logError;
  List<CollectionExclusion> _excluded = const [];
  bool _excludedLoading = false;
  String? _excludedError;

  @override
  void initState() {
    super.initState();
    if (widget.loadLog != null) unawaited(_loadLog());
    if (widget.loadExclusions != null) unawaited(_loadExcluded());
  }

  Future<void> _loadLog() async {
    setState(() {
      _logLoading = true;
      _logError = null;
    });
    try {
      final photos = await widget.loadLog!();
      if (mounted) setState(() => _log = photos);
    } catch (e) {
      if (mounted) {
        setState(() => _logError = Errors.message(e, 'load the photos added'));
      }
    }
    if (mounted) setState(() => _logLoading = false);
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
        if (widget.loadLog != null) unawaited(_loadLog());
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
    if (folder == null || !mounted || _rule.folders.contains(folder)) return;
    setState(() => _rule = _rule.copyWith(folders: [..._rule.folders, folder]));
  }

  void _save() {
    if (_rule.isEmpty) {
      setState(() => _error = Errors.autoAddNeedsRule);
      return;
    }
    if (_rule.from != null &&
        _rule.to != null &&
        _rule.from!.isAfter(_rule.to!)) {
      setState(() => _error = Errors.autoAddRuleInvalid);
      return;
    }
    Navigator.of(context).pop(
      AutoAddDialogResult(
        rule: AutoAddRule(
          from: _rule.from,
          to: _rule.to,
          folders: [
            for (final f in _rule.folders)
              PhotoFolderRule(serial: f.serial, path: f.path),
          ],
          tags: _rule.tags,
        ),
        paused: _rule.paused,
      ),
    );
  }

  static String _folderOf(String relPath) => relPath.contains('/')
      ? relPath.substring(0, relPath.lastIndexOf('/'))
      : '';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final gap = SizedBox(height: tokens.spacingMd);
    return AlertDialog(
      title: const Text('Fill automatically'),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'New photos that match are added to this album. Photos are '
              'never copied or moved, nothing is read from what a picture '
              'shows, and a photo you take out is not added again.',
              style: TextStyle(color: tokens.mutedForeground),
            ),
            gap,
            AutoAddRuleForm(
              value: _rule,
              error: _error,
              onChanged: (next) => setState(() {
                _rule = next;
                _error = null;
              }),
              onAddFolder: widget.pickFolder == null ? null : _addFolder,
              availableTags: widget.tags,
              tagsError: widget.tagsError,
            ),
            if (widget.loadLog != null) ...[
              gap,
              AutoAddLogList(
                photos: [
                  for (final photo in _log)
                    AutoAddLogItem(
                      id: '${photo.deviceSerial}:${photo.relPath}',
                      name: photo.relPath.split('/').last,
                      folder: _folderOf(photo.relPath),
                      addedAt: photo.addedAt.toLocal(),
                    ),
                ],
                isLoading: _logLoading,
                error: _logError,
              ),
            ],
            if (widget.loadExclusions != null) ...[
              gap,
              CollectionExclusionList(
                photos: [
                  for (final photo in _excluded)
                    CollectionExclusionItem(
                      id: photo.id,
                      name: photo.relPath.split('/').last,
                      folder: _folderOf(photo.relPath),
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
        if (widget.initial != null)
          TextButton(
            key: const ValueKey('auto_add_remove'),
            onPressed: () =>
                Navigator.of(context).pop(const AutoAddDialogResult()),
            child: const Text('Stop filling'),
          ),
        TextButton(
          key: const ValueKey('auto_add_cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('auto_add_save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
