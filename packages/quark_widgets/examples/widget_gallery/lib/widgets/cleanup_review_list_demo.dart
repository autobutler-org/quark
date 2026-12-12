import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Holds the marks [CleanupReviewList] refuses to hold, so tapping a burst
/// frame flips it between Keep and Delete and a row's circle marks it, the
/// way a page would. Nothing starts marked.
class CleanupReviewListDemo extends StatefulWidget {
  /// Creates the demo, reporting every callback through [log].
  const CleanupReviewListDemo({required this.log, super.key});

  /// The gallery's event logger.
  final void Function(String event) log;

  @override
  State<CleanupReviewListDemo> createState() => _CleanupReviewListDemoState();
}

class _CleanupReviewListDemoState extends State<CleanupReviewListDemo> {
  static const _bursts = [
    CleanupBurstSet(
      id: 'b1',
      frames: [
        DuplicatePhotoItem(id: 'f1', name: 'IMG_0101.jpg', location: 'Camera'),
        DuplicatePhotoItem(id: 'f2', name: 'IMG_0102.jpg', location: 'Camera'),
        DuplicatePhotoItem(id: 'f3', name: 'IMG_0103.jpg', location: 'Camera'),
      ],
    ),
  ];

  static final _screenshots = [
    LargeMediaItem(
      id: 's1',
      name: 'Screenshot_20260301-091500.png',
      sizeBytes: 1 << 20,
      modified: DateTime(2026, 3, 1),
      location: 'Pictures/Screenshots',
    ),
  ];

  static final _videos = [
    LargeMediaItem(
      id: 'v1',
      name: 'birthday.mov',
      sizeBytes: 3 << 30,
      modified: DateTime(2026, 5, 4),
      location: 'Camera',
      isVideo: true,
    ),
  ];

  static const _sizes = {
    'f1': 4 << 20,
    'f2': 4 << 20,
    'f3': 4 << 20,
    's1': 1 << 20,
    'v1': 3 << 30,
  };

  final Set<String> _selected = {};

  @override
  Widget build(BuildContext context) {
    return CleanupReviewList(
      bursts: _bursts,
      screenshots: _screenshots,
      largeVideos: _videos,
      screenshotTotal: 240,
      selectedIds: _selected,
      selectedBytes: _selected.fold(0, (sum, id) => sum + (_sizes[id] ?? 0)),
      thumbnailBuilder: (context, id) =>
          const ColoredBox(color: Color(0xFF7C8AA0)),
      onOpen: (id) => widget.log('CleanupReviewList.onOpen($id)'),
      onToggle: (id) {
        widget.log('CleanupReviewList.onToggle($id)');
        setState(() {
          if (!_selected.remove(id)) _selected.add(id);
        });
      },
      onDeleteSelected: () => widget.log(
        'CleanupReviewList.onDeleteSelected(${_selected.join(', ')})',
      ),
      onClearSelection: () {
        widget.log('CleanupReviewList.onClearSelection');
        setState(_selected.clear);
      },
    );
  }
}
