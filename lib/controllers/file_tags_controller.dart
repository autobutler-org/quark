import 'package:flutter/foundation.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/services/file_tags_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ListFileTagsFn = Future<List<PhotoTag>> Function();
typedef ApplyFileTagsFn =
    Future<PhotoTagsApplied> Function(
      List<FileTagTarget> files, {
      List<String> add,
      List<int> remove,
    });
typedef RenameFileTagFn = Future<PhotoTag> Function(int id, String name);
typedef DeleteFileTagFn = Future<void> Function(int id);
typedef ListTagsOnFileFn = Future<List<PhotoTag>> Function(FileTagTarget file);
typedef ListFilesByTagFn =
    Future<List<FileNode>> Function(List<int> tagIds, {List<String>? serials});

/// State behind file tags (#337): the signed-in account's tag list with item
/// counts, the caller's tags on an open file or folder, the active tag filter
/// for the Files page, and apply/rename/remove operations.
///
/// Service calls arrive as injectable function parameters defaulting to
/// [FileTagsService] so tests can pass fakes without a mocking library.
class FileTagsController extends ChangeNotifier with SafeNotifier {
  FileTagsController({
    ListFileTagsFn listTags = FileTagsService.listTags,
    ApplyFileTagsFn applyTags = FileTagsService.applyTags,
    RenameFileTagFn renameTag = FileTagsService.renameTag,
    DeleteFileTagFn deleteTag = FileTagsService.deleteTag,
    ListTagsOnFileFn listTagsOnFile = FileTagsService.listTagsOnFile,
    ListFilesByTagFn listFilesByTag = FileTagsService.listFilesByTag,
  }) : _listTags = listTags,
       _applyTags = applyTags,
       _renameTag = renameTag,
       _deleteTag = deleteTag,
       _listTagsOnFile = listTagsOnFile,
       _listFilesByTag = listFilesByTag;

  final ListFileTagsFn _listTags;
  final ApplyFileTagsFn _applyTags;
  final RenameFileTagFn _renameTag;
  final DeleteFileTagFn _deleteTag;
  final ListTagsOnFileFn _listTagsOnFile;
  final ListFilesByTagFn _listFilesByTag;

  List<PhotoTag> _tags = const [];
  bool _hasLoaded = false;
  Object? _error;
  bool _isApplying = false;
  final Set<int> _busyTags = {};

  FileTagTarget? _item;
  List<PhotoTag> _itemTags = const [];
  Object? _itemError;

  final List<int> _selectedTagIds = [];

  int _generation = 0;
  int _itemGeneration = 0;

  /// The account's tags, in the Quark's order.
  List<PhotoTag> get tags => _tags;

  /// The account's tags formatted for package widgets.
  List<PhotoTagItem> get tagItems => [
    for (final tag in _tags)
      PhotoTagItem(id: '${tag.id}', name: tag.name, count: tag.count),
  ];

  /// Whether at least one load of the tag list has succeeded.
  bool get hasLoaded => _hasLoaded;

  /// Why the last tag list load failed, or null.
  Object? get error => _error;

  /// Whether an [apply] call is currently in flight.
  bool get isApplying => _isApplying;

  /// Ids of tags with a rename or delete currently in flight.
  Set<int> get busyTagIds => Set.unmodifiable(_busyTags);

  /// The file or folder [loadItem] last requested, or null.
  FileTagTarget? get item => _item;

  /// The caller's tags on [item].
  List<PhotoTag> get itemTags => _itemTags;

  /// The caller's tags on [item] formatted for package widgets.
  List<PhotoTagItem> get itemTagItems => [
    for (final tag in _itemTags) PhotoTagItem(id: '${tag.id}', name: tag.name),
  ];

  /// Why the last [loadItem] failed, or null.
  Object? get itemError => _itemError;

  /// Selected tag ids currently filtering the Files listing, in order chosen.
  List<int> get selectedTagIds => List.unmodifiable(_selectedTagIds);

  /// Whether at least one tag filter is active.
  bool get hasFilter => _selectedTagIds.isNotEmpty;

  /// Active filter chips ready for [PhotoFilterBar].
  List<PhotoFilterItem> get activeFilterItems {
    final byId = {for (final tag in _tags) tag.id: tag.name};
    return [
      for (final id in _selectedTagIds)
        PhotoFilterItem(
          id: '$id',
          label: byId[id] ?? 'Tag',
          icon: QuarkIcons.photo_tag,
        ),
    ];
  }

  /// Fetches the account's tags. A newer load supersedes an earlier one.
  Future<void> load() async {
    final generation = ++_generation;
    notifyListeners();
    try {
      final tags = await _listTags();
      if (!_isCurrent(generation)) return;
      _tags = tags;
      _error = null;
      _hasLoaded = true;
      _pruneDeletedFilterIds();
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _error = error;
    } finally {
      if (_isCurrent(generation)) notifyListeners();
    }
  }

  /// Fetches the caller's tags on [item].
  Future<void> loadItem(FileTagTarget item) async {
    final generation = ++_itemGeneration;
    if (item != _item) _itemTags = const [];
    _item = item;
    _itemError = null;
    notifyListeners();
    try {
      final tags = await _listTagsOnFile(item);
      if (!_isCurrentItem(generation)) return;
      _itemTags = tags;
    } catch (error) {
      if (!_isCurrentItem(generation)) return;
      _itemError = error;
    } finally {
      if (_isCurrentItem(generation)) notifyListeners();
    }
  }

  /// Clears the open item state when a tag sheet closes.
  void clearItem() {
    _itemGeneration++;
    _item = null;
    _itemTags = const [];
    _itemError = null;
    notifyListeners();
  }

  /// Applies tag additions and removals to [files] and refreshes the tag list.
  Future<PhotoTagsApplied?> apply(
    List<FileTagTarget> files, {
    List<String> add = const [],
    List<int> remove = const [],
  }) async {
    if (_isApplying) return null;
    _isApplying = true;
    notifyListeners();
    try {
      final applied = await _applyTags(files, add: add, remove: remove);
      await _reload();
      return applied;
    } finally {
      _isApplying = false;
      notifyListeners();
    }
  }

  /// Renames tag [id] to [name]. Returns null on success or the raw error.
  Future<Object?> rename(int id, String name) =>
      _act(id, () => _renameTag(id, name));

  /// Deletes tag [id]. Returns null on success or the raw error.
  Future<Object?> remove(int id) => _act(id, () => _deleteTag(id));

  /// Toggles tag [id] in the active Files tag filter.
  void setFilterTag(int id, bool selected) {
    final bool changed;
    if (selected) {
      changed = !_selectedTagIds.contains(id);
      if (changed) _selectedTagIds.add(id);
    } else {
      changed = _selectedTagIds.remove(id);
    }
    if (changed) notifyListeners();
  }

  /// Removes a single tag [id] from the active Files tag filter.
  void clearFilterTag(int id) {
    if (_selectedTagIds.remove(id)) notifyListeners();
  }

  /// Clears all active tag filters.
  void clearFilters() {
    if (_selectedTagIds.isEmpty) return;
    _selectedTagIds.clear();
    notifyListeners();
  }

  /// Lists readable files and folders matching every active tag filter.
  Future<List<FileNode>> listMatchingFiles({List<String>? serials}) {
    if (_selectedTagIds.isEmpty) return Future.value(const <FileNode>[]);
    return _listFilesByTag(
      List<int>.unmodifiable(_selectedTagIds),
      serials: serials,
    );
  }

  Future<Object?> _act(int id, Future<void> Function() request) async {
    if (_busyTags.contains(id)) return null;
    _busyTags.add(id);
    notifyListeners();
    try {
      await request();
      await _reload();
      return null;
    } catch (error) {
      return error;
    } finally {
      _busyTags.remove(id);
      notifyListeners();
    }
  }

  Future<void> _reload() async {
    final item = _item;
    await Future.wait([load(), if (item != null) loadItem(item)]);
  }

  void _pruneDeletedFilterIds() {
    if (_selectedTagIds.isEmpty) return;
    final known = {for (final tag in _tags) tag.id};
    _selectedTagIds.removeWhere((id) => !known.contains(id));
  }

  bool _isCurrent(int generation) => !isDisposed && generation == _generation;

  bool _isCurrentItem(int generation) =>
      !isDisposed && generation == _itemGeneration;
}
