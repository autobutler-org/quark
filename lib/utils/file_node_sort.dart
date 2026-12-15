import 'package:quark/models/file_list_column.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_node_display.dart';

final _noTime = DateTime.fromMillisecondsSinceEpoch(0);

/// Returns [files] sorted with directories first, then ordered by [column] and
/// [direction], breaking ties by case-insensitive file name.
List<FileNode> sortFileNodes(
  List<FileNode> files, {
  required SortColumn column,
  required SortDirection direction,
}) {
  final sorted = List<FileNode>.from(files);
  sorted.sort((a, b) {
    // Directories always first.
    final dirCmp = (b.isDir ? 1 : 0) - (a.isDir ? 1 : 0);
    if (dirCmp != 0) return dirCmp;

    final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    final byColumn = switch (column) {
      SortColumn.name => byName,
      SortColumn.type => fileKindText(a).compareTo(fileKindText(b)),
      SortColumn.modified => (a.modifiedAt ?? _noTime).compareTo(
        b.modifiedAt ?? _noTime,
      ),
      SortColumn.size => a.size.compareTo(b.size),
      SortColumn.device => a.deviceName.toLowerCase().compareTo(
        b.deviceName.toLowerCase(),
      ),
    };
    // Many files share a kind or a device: name settles the tie, so equal rows
    // do not land in whatever order the sort left them.
    final cmp = byColumn != 0 ? byColumn : byName;
    return direction == SortDirection.asc ? cmp : -cmp;
  });
  return sorted;
}
