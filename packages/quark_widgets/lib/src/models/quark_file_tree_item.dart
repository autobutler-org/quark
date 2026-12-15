import 'quark_file_kind.dart';
import 'quark_file_tree_device.dart';

/// One visible row of a `QuarkFileTree`: a file or folder, or a message
/// beneath an expanded folder.
///
/// The caller flattens its tree into these in display order, so the widget
/// only ever builds the rows on screen.
sealed class QuarkFileTreeItem {
  const QuarkFileTreeItem({required this.id, required this.depth});

  /// The row's stable handle, unique within the tree. Callbacks hand it back,
  /// and it is the suffix of the row's key.
  final String id;

  /// Zero-based indentation depth below the tree's root.
  final int depth;
}

/// A file or folder row in a `QuarkFileTree`.
final class QuarkFileTreeNode extends QuarkFileTreeItem {
  /// Creates a row for [name], drawn with the icon for [kind].
  const QuarkFileTreeNode({
    required super.id,
    required super.depth,
    required this.name,
    required this.kind,
    this.isExpanded = false,
    this.isLoading = false,
    this.devices = const [],
  });

  /// The file or folder name.
  final String name;

  /// What the row is. [QuarkFileKind.folder] rows expand and collapse.
  final QuarkFileKind kind;

  /// Whether this folder's children are shown below it. Ignored for files.
  final bool isExpanded;

  /// Whether this folder's children are being fetched.
  final bool isLoading;

  /// The storage devices the item is on, each drawn as a dot in its color.
  /// Empty draws none, which suits a Quark with a single drive.
  final List<QuarkFileTreeDevice> devices;

  /// Whether the row is a folder.
  bool get isFolder => kind == QuarkFileKind.folder;
}

/// A message row beneath the expanded folder [parentId]: "Empty folder", or
/// a failure the caller wrote with a retry.
final class QuarkFileTreeMessage extends QuarkFileTreeItem {
  /// Creates a message row for the folder [parentId].
  const QuarkFileTreeMessage({
    required super.id,
    required super.depth,
    required this.parentId,
    required this.message,
    this.isError = false,
  });

  /// The caller's handle on the folder this message belongs to, handed back
  /// by `QuarkFileTree.onRetryFolder` and used in the Retry button's key.
  final String parentId;

  /// The text shown, as the caller wrote it.
  final String message;

  /// Whether the folder failed to load: drawn in the error color with a
  /// Retry button.
  final bool isError;
}
