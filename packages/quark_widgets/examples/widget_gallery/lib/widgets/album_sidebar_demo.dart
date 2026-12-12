import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Holds the selection, expansion, sort and whether the whole section is
/// folded, all of which [AlbumSidebar] refuses to hold, so
/// tapping "All photos", a smart album or an album moves the highlight the
/// way a page would.
/// The sort only moves the check: reordering is the caller's job.
class AlbumSidebarDemo extends StatefulWidget {
  /// Creates the demo over [albums], reporting every callback through [log].
  const AlbumSidebarDemo({
    required this.albums,
    required this.log,
    this.shrinkWrap = false,
    this.coverBuilder,
    super.key,
  });

  /// The fake albums to list.
  final List<AlbumItem> albums;

  /// The gallery's event logger.
  final void Function(String event) log;

  /// Passed through to [AlbumSidebar.shrinkWrap].
  final bool shrinkWrap;

  /// Passed through to [AlbumSidebar.coverBuilder].
  final Widget Function(BuildContext context, AlbumItem album)? coverBuilder;

  @override
  State<AlbumSidebarDemo> createState() => _AlbumSidebarDemoState();
}

class _AlbumSidebarDemoState extends State<AlbumSidebarDemo> {
  final Set<int> _expanded = {3};
  int? _selected;
  SmartAlbum? _smart;
  AlbumSort _sort = AlbumSort.nameAsc;
  bool _sectionExpanded = true;

  @override
  Widget build(BuildContext context) {
    return AlbumSidebar(
      albums: widget.albums,
      expandedIds: _expanded,
      selectedAlbumId: _selected,
      shrinkWrap: widget.shrinkWrap,
      coverBuilder: widget.coverBuilder,
      onAllPhotosSelected: () {
        widget.log('AlbumSidebar.onAllPhotosSelected');
        setState(() {
          _selected = null;
          _smart = null;
        });
      },
      smartAlbums: SmartAlbum.values,
      smartAlbumCounts: const {
        SmartAlbum.recentlyAdded: 42,
        SmartAlbum.recentlyDeleted: 3,
      },
      selectedSmartAlbum: _smart,
      onSmartAlbumSelected: (smart) {
        widget.log('AlbumSidebar.onSmartAlbumSelected(${smart.id})');
        setState(() {
          _selected = null;
          _smart = smart;
        });
      },
      onAlbumSelected: (a) {
        widget.log('AlbumSidebar.onAlbumSelected(${a.name})');
        setState(() {
          _selected = a.id;
          _smart = null;
        });
      },
      onToggleExpanded: (id) {
        widget.log('AlbumSidebar.onToggleExpanded($id)');
        setState(() {
          if (!_expanded.remove(id)) _expanded.add(id);
        });
      },
      onCreateAlbum: () => widget.log('AlbumSidebar.onCreateAlbum'),
      onCreateCollection: () => widget.log('AlbumSidebar.onCreateCollection'),
      onAlbumMenu: (a, _) => widget.log('AlbumSidebar.onAlbumMenu(${a.name})'),
      sort: _sort,
      onSortChanged: (s) {
        widget.log('AlbumSidebar.onSortChanged(${s.id})');
        setState(() => _sort = s);
      },
      isSectionExpanded: _sectionExpanded,
      onToggleSection: () {
        widget.log('AlbumSidebar.onToggleSection');
        setState(() => _sectionExpanded = !_sectionExpanded);
      },
    );
  }
}
