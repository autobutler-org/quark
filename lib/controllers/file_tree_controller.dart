import 'package:flutter/foundation.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_node_sort.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Fetches the immediate children of [path] for [FileTreeController].
typedef FetchTreeFilesFn =
    Future<List<FileNode>> Function(String path, {List<String>? serials});

/// One visible row in the flattened file tree rendered by `FileTreePanel`.
sealed class FileTreeEntry {
  const FileTreeEntry({required this.depth});

  /// Zero-based indentation depth relative to the tree root.
  final int depth;
}

/// A folder or file row in the flattened tree.
final class FileTreeNodeEntry extends FileTreeEntry {
  const FileTreeNodeEntry({
    required this.node,
    required super.depth,
    required this.isExpanded,
    required this.isLoading,
    required this.isSelected,
  });

  /// The file or folder represented by this row.
  final FileNode node;

  /// Whether this directory row is currently expanded. Always false for files.
  final bool isExpanded;

  /// Whether this directory's first listing is currently in flight.
  final bool isLoading;

  /// Whether this row matches the file currently shown in the viewer pane.
  final bool isSelected;
}

/// An inline placeholder shown beneath an expanded folder that has no entries.
final class FileTreeEmptyEntry extends FileTreeEntry {
  const FileTreeEmptyEntry({required this.parentPath, required super.depth});

  /// Normalized API path of the empty expanded folder.
  final String parentPath;
}

/// An inline error row shown beneath an expanded folder whose fetch failed.
final class FileTreeErrorEntry extends FileTreeEntry {
  const FileTreeErrorEntry({
    required this.parentPath,
    required super.depth,
    required this.error,
  });

  /// Normalized API path of the folder that failed to load.
  final String parentPath;

  /// The failure thrown by `fetchFiles`.
  final Object error;
}

/// State and lazy-loading cache for the wide-screen Files tree sidebar (#3242).
///
/// Tracks expanded folders, lazily fetches each expanded folder through
/// [fetchFiles], sorts every level with [sortFileNodes], guards async updates
/// with per-path and whole-tree generation counters so stale results never
/// overwrite newer state, and keeps [selectedFile] consistent across refreshes
/// and optimistic mutations.
class FileTreeController extends ChangeNotifier with SafeNotifier {
  /// Creates a tree controller backed by [fetchFiles].
  FileTreeController({this.fetchFiles = FilesService.getFiles});

  /// Directory listing loader; injectable for unit tests.
  final FetchTreeFilesFn fetchFiles;

  String _rootPath = '';
  List<String>? _serials;
  SortColumn _sortColumn = SortColumn.name;
  SortDirection _sortDirection = SortDirection.asc;

  final Set<String> _expandedPaths = {};
  final Map<String, List<FileNode>> _childrenByPath = {};
  final Set<String> _loadingPaths = {};
  final Map<String, Object> _errorsByPath = {};
  final Map<String, int> _pathGenerations = {};

  int _treeGeneration = 0;
  bool _rootLoaded = false;
  Object? _rootError;
  FileNode? _selectedFile;

  /// Normalized path of the root folder shown by this tree.
  String get rootPath => _rootPath;

  /// The file currently selected for preview in the right pane, or null.
  FileNode? get selectedFile => _selectedFile;

  /// How many times [selectedFile] was replaced through [reloadFile]. The pane
  /// opens it afresh for each.
  int get selectedReloads => _selectedReloads;
  int _selectedReloads = 0;

  /// Whether any subfolder is currently expanded.
  bool get hasExpandedFolders => _expandedPaths.isNotEmpty;

  /// Whether the root folder is currently loading without cached data yet.
  bool get isRootLoading => _loadingPaths.contains(_rootPath);

  /// The last error encountered while loading the root folder, if any.
  Object? get rootError => _rootError;

  /// Whether the root folder has at least one loaded listing cached.
  bool get hasRootData => _rootLoaded || _childrenByPath.containsKey(_rootPath);

  /// Flattened tree rows in display order, respecting current sort and expansion.
  ///
  /// Built once per change and reused until the next [notifyListeners], so a
  /// rebuild that changes nothing never re-sorts a folder of tens of
  /// thousands of entries, and the list keeps its identity between changes.
  List<FileTreeEntry> get entries => _entries ??= _buildEntries();

  List<FileTreeEntry>? _entries;

  List<FileTreeEntry> _buildEntries() {
    final rootItems = _childrenByPath[_rootPath];
    if (rootItems == null) return const [];
    final result = <FileTreeEntry>[];
    final visited = <String>{_rootPath};
    _appendEntries(_rootPath, rootItems, 0, visited, result);
    return List.unmodifiable(result);
  }

  /// Every state change goes through here, so it is where [entries] goes stale.
  @override
  void notifyListeners() {
    _entries = null;
    super.notifyListeners();
  }

  /// Updates the active root, drive filter, and sort order.
  ///
  /// When [rootPath] or [serials] changes, cached listings are dropped and
  /// in-flight folder loads are invalidated via [_treeGeneration]. Expansion
  /// paths and [selectedFile] are preserved when they still belong within the
  /// new scope and cleared otherwise.
  void configure({
    required String rootPath,
    required List<String>? serials,
    required SortColumn sortColumn,
    required SortDirection sortDirection,
  }) {
    final normalizedRoot = normalizePath(rootPath);
    final rootChanged = normalizedRoot != _rootPath;
    final serialsChanged = !listEquals(serials, _serials);
    final sortChanged =
        sortColumn != _sortColumn || sortDirection != _sortDirection;

    if (!rootChanged && !serialsChanged && !sortChanged) return;

    _sortColumn = sortColumn;
    _sortDirection = sortDirection;

    if (rootChanged || serialsChanged) {
      _treeGeneration++;
      _rootPath = normalizedRoot;
      _serials = serials == null ? null : List<String>.unmodifiable(serials);
      _childrenByPath.clear();
      _loadingPaths.clear();
      _errorsByPath.clear();
      _pathGenerations.clear();
      _rootLoaded = false;
      _rootError = null;

      _expandedPaths.removeWhere(
        (path) => !isWithin(_rootPath, path) || path == _rootPath,
      );

      final selected = _selectedFile;
      if (selected != null) {
        final outsideRoot = !isWithin(_rootPath, selected.apiPath);
        final outsideSerials =
            _serials != null && !_serials!.contains(selected.deviceSerial);
        if (outsideRoot || outsideSerials) {
          _selectedFile = null;
        }
      }
    }

    notifyListeners();
  }

  /// Feeds [files] into the root cache when [path] still matches [rootPath].
  void syncRootFiles(String path, List<FileNode> files) {
    final normalized = normalizePath(path);
    if (normalized != _rootPath) return;

    _childrenByPath[_rootPath] = files;
    _rootLoaded = true;
    _rootError = null;
    _loadingPaths.remove(_rootPath);
    _errorsByPath.remove(_rootPath);
    _reconcileFolderContents(_rootPath, files);
    notifyListeners();
  }

  /// Records a root listing error when [path] still matches [rootPath].
  void syncRootError(String path, Object error) {
    final normalized = normalizePath(path);
    if (normalized != _rootPath) return;

    _rootError = error;
    _loadingPaths.remove(_rootPath);
    notifyListeners();
  }

  /// Fetches the children of [path] if it is still within the current tree.
  Future<void> loadFolder(String path) async {
    final normalized = normalizePath(path);
    if (normalized != _rootPath && !isWithin(_rootPath, normalized)) return;

    final treeGen = _treeGeneration;
    final pathGen = (_pathGenerations[normalized] ?? 0) + 1;
    _pathGenerations[normalized] = pathGen;
    _loadingPaths.add(normalized);
    _errorsByPath.remove(normalized);
    if (normalized == _rootPath) _rootError = null;
    notifyListeners();

    try {
      final files = await fetchFiles(normalized, serials: _serials);
      if (isDisposed ||
          treeGen != _treeGeneration ||
          _pathGenerations[normalized] != pathGen) {
        return;
      }
      _childrenByPath[normalized] = files;
      _loadingPaths.remove(normalized);
      _errorsByPath.remove(normalized);
      if (normalized == _rootPath) {
        _rootLoaded = true;
        _rootError = null;
      }
      _reconcileFolderContents(normalized, files);
      notifyListeners();
    } catch (error) {
      if (isDisposed ||
          treeGen != _treeGeneration ||
          _pathGenerations[normalized] != pathGen) {
        return;
      }
      _loadingPaths.remove(normalized);
      _errorsByPath[normalized] = error;
      if (normalized == _rootPath) {
        _rootError = error;
      }
      notifyListeners();
    }
  }

  /// Expands or collapses [folder], lazily fetching its contents on first open
  /// or when retrying after an error.
  Future<void> toggleFolder(FileNode folder) async {
    if (!folder.isDir) return;
    final path = normalizePath(folder.apiPath);
    if (path.isEmpty || path == _rootPath) return;

    if (_expandedPaths.contains(path)) {
      _expandedPaths.remove(path);
      notifyListeners();
      return;
    }

    _expandedPaths.add(path);
    notifyListeners();

    if (!_childrenByPath.containsKey(path) || _errorsByPath.containsKey(path)) {
      await loadFolder(path);
    }
  }

  /// Collapses every expanded subfolder back to the root level.
  void collapseAll() {
    if (_expandedPaths.isEmpty) return;
    _expandedPaths.clear();
    notifyListeners();
  }

  /// Marks [file] as the active previewed file.
  void selectFile(FileNode file) {
    if (file.isDir) return;
    if (_selectedFile != null && _sameNode(_selectedFile!, file)) {
      _selectedFile = file;
      notifyListeners();
      return;
    }
    _selectedFile = file;
    notifyListeners();
  }

  /// Opens [file] afresh in the pane if it is the one showing: the app has just
  /// replaced its content, as a version restore does (#5391).
  void reloadFile(FileNode file) {
    final selected = _selectedFile;
    if (selected == null || !_sameNode(selected, file)) return;
    _selectedReloads++;
    notifyListeners();
  }

  /// Clears the currently selected file.
  void clearSelection() {
    if (_selectedFile == null) return;
    _selectedFile = null;
    notifyListeners();
  }

  /// Refreshes all currently expanded folders (and optionally the root).
  Future<void> refreshExpandedFolders({bool includeRoot = false}) async {
    final targets = <String>[
      if (includeRoot) _rootPath,
      ..._expandedPaths.toList()..sort((a, b) => a.length.compareTo(b.length)),
    ];
    if (targets.isEmpty) return;
    await Future.wait([for (final path in targets) loadFolder(path)]);
  }

  /// Optimistically removes [node] (and any expanded descendants) from cached
  /// tree state, clearing [selectedFile] if it was removed.
  void removeNodeOptimistically(FileNode node) {
    final nodePath = normalizePath(node.apiPath);
    final parent = normalizePath(parentPath(nodePath));
    final parentChildren = _childrenByPath[parent];
    if (parentChildren != null) {
      _childrenByPath[parent] = parentChildren
          .where((existing) => !_sameNode(existing, node))
          .toList();
    }

    if (node.isDir && nodePath.isNotEmpty) {
      _dropSubtree(nodePath);
    }

    final selected = _selectedFile;
    if (selected != null) {
      final matchesFile = _sameNode(selected, node);
      final insideDeletedDir =
          node.isDir &&
          nodePath.isNotEmpty &&
          isWithin(nodePath, selected.apiPath);
      if (matchesFile || insideDeletedDir) {
        _selectedFile = null;
      }
    }

    notifyListeners();
  }

  /// Optimistically inserts a new folder named [folderName] under [parentDir]
  /// if that folder's listing is already cached.
  void addFolderOptimistically(
    String parentDir,
    String folderName, {
    FileNode? template,
  }) {
    final parent = normalizePath(parentDir);
    final current = _childrenByPath[parent];
    if (current == null) return;

    final dirPath = parent.isEmpty
        ? '$folderName/'
        : '${toRootDir(parent)}/$folderName/';
    final placeholder = FileNode(
      name: folderName,
      size: 0,
      isDir: true,
      deviceName: template?.deviceName ?? '',
      devicePath: template?.devicePath ?? '',
      deviceSerial: template?.deviceSerial ?? '',
      dirPath: dirPath,
    );
    _childrenByPath[parent] = [...current, placeholder];
    notifyListeners();
  }

  /// Drops all cached folders, expansions, and selection when switching Quarks.
  void resetForHostChange() {
    _treeGeneration++;
    _expandedPaths.clear();
    _childrenByPath.clear();
    _loadingPaths.clear();
    _errorsByPath.clear();
    _pathGenerations.clear();
    _rootLoaded = false;
    _rootError = null;
    _selectedFile = null;
    notifyListeners();
  }

  void _appendEntries(
    String folderPath,
    List<FileNode> rawItems,
    int depth,
    Set<String> visited,
    List<FileTreeEntry> out,
  ) {
    final sorted = sortFileNodes(
      rawItems,
      column: _sortColumn,
      direction: _sortDirection,
    );
    for (final node in sorted) {
      final path = _nodePath(folderPath, node);
      final expanded = node.isDir && _expandedPaths.contains(path);
      final loading = node.isDir && _loadingPaths.contains(path);
      final selected =
          !node.isDir &&
          _selectedFile != null &&
          _sameNode(_selectedFile!, node);

      out.add(
        FileTreeNodeEntry(
          node: node,
          depth: depth,
          isExpanded: expanded,
          isLoading: loading,
          isSelected: selected,
        ),
      );

      if (!expanded || !visited.add(path)) continue;

      final children = _childrenByPath[path];
      final error = _errorsByPath[path];
      if (children == null && error != null) {
        out.add(
          FileTreeErrorEntry(parentPath: path, depth: depth + 1, error: error),
        );
      } else if (children != null) {
        if (children.isEmpty) {
          out.add(FileTreeEmptyEntry(parentPath: path, depth: depth + 1));
        } else {
          _appendEntries(path, children, depth + 1, visited, out);
        }
      }
      visited.remove(path);
    }
  }

  void _reconcileFolderContents(String folderPath, List<FileNode> files) {
    // Drop cached/expanded child folders that disappeared from [folderPath].
    final liveDirs = <String>{
      for (final file in files)
        if (file.isDir) _nodePath(folderPath, file),
    };
    final goneSubtrees = _expandedPaths
        .where(
          (path) =>
              normalizePath(parentPath(path)) == folderPath &&
              !liveDirs.contains(path),
        )
        .toList();
    for (final gone in goneSubtrees) {
      _dropSubtree(gone);
    }

    final selected = _selectedFile;
    if (selected == null) return;
    final selectedPath = normalizePath(selected.apiPath);
    if (!isWithin(folderPath, selectedPath)) return;

    if (normalizePath(parentPath(selectedPath)) == folderPath) {
      final match = files
          .where(
            (candidate) => !candidate.isDir && _sameNode(candidate, selected),
          )
          .firstOrNull;
      _selectedFile = match;
      return;
    }

    if (goneSubtrees.any((gone) => isWithin(gone, selectedPath))) {
      _selectedFile = null;
    }
  }

  void _dropSubtree(String folderPath) {
    bool isTargetOrChild(String path) =>
        path == folderPath || path.startsWith('$folderPath/');
    _expandedPaths.removeWhere(isTargetOrChild);
    _childrenByPath.removeWhere((path, _) => isTargetOrChild(path));
    _errorsByPath.removeWhere((path, _) => isTargetOrChild(path));
    _loadingPaths.removeWhere(isTargetOrChild);
    _pathGenerations.removeWhere((path, _) => isTargetOrChild(path));
  }

  static String _nodePath(String parentDir, FileNode node) {
    if (node.dirPath.trim().isNotEmpty) {
      return normalizePath(node.apiPath);
    }
    return joinPath(parentDir, node.name);
  }

  static bool _sameNode(FileNode a, FileNode b) =>
      normalizePath(a.apiPath) == normalizePath(b.apiPath) &&
      a.deviceSerial == b.deviceSerial;
}
