/// Which layout the Files page shows for a folder's entries (#3242).
enum FileBrowserViewMode {
  /// Rows with configurable metadata columns.
  list('list'),

  /// Cards in a responsive grid.
  grid('grid'),

  /// A wide-screen split view with a collapsible folder tree on the left and
  /// an embedded file viewer/editor on the right.
  tree('tree');

  const FileBrowserViewMode(this.id);

  /// The persisted identifier for this mode.
  final String id;

  /// Resolves a stored [id], falling back to [list] for null or unknown values.
  static FileBrowserViewMode parse(String? id) => switch (id) {
    'grid' => grid,
    'tree' => tree,
    _ => list,
  };
}
