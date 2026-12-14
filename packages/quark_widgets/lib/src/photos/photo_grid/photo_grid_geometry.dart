import 'dart:math' as math;

/// Where every tile of a laid-out `PhotoGrid` sits along its scroll axis,
/// measured from the top of the grid, worked out from the grid's numbers
/// rather than from built tiles (#4494).
///
/// The grid lays itself out exactly this way: tiles [gap] apart in rows of
/// [crossAxisCount], each section a header [headerExtent] tall over its rows
/// and [gap] below them, or without sections one grid with [gap] around it.
/// So a caller can scroll to a photo whose section was never built, and say
/// which photo is under any scroll offset.
class PhotoGridGeometry {
  /// The geometry of a grid [crossAxisExtent] wide holding [sectionCounts]
  /// photos per section, or [photoCount] photos with no sections when
  /// [sectionCounts] is empty.
  PhotoGridGeometry({
    required double crossAxisExtent,
    required this.crossAxisCount,
    required this.gap,
    required this.headerExtent,
    required this.photoCount,
    List<int> sectionCounts = const [],
  }) : _tile = math.max(
         0,
         (crossAxisExtent - (crossAxisCount + 1) * gap) / crossAxisCount,
       ) {
    var offset = 0.0;
    var first = 0;
    for (final count in sectionCounts) {
      if (count == 0) continue;
      _starts.add(offset);
      _firsts.add(first);
      _counts.add(count);
      offset += headerExtent + _rows(count) * _stride;
      first += count;
    }
    _totalExtent = _starts.isNotEmpty
        ? offset
        : (photoCount == 0 ? 0.0 : gap + _rows(photoCount) * _stride);
  }

  /// How many tiles fit across a row.
  final int crossAxisCount;

  /// The space between tiles, and around them.
  final double gap;

  /// How tall each section's header is.
  final double headerExtent;

  /// How many photos the grid holds.
  final int photoCount;

  final double _tile;
  final List<double> _starts = [];
  final List<int> _firsts = [];
  final List<int> _counts = [];
  late final double _totalExtent;

  double get _stride => _tile + gap;

  int _rows(int count) => (count + crossAxisCount - 1) ~/ crossAxisCount;

  /// Whether the grid is split into sections with headers.
  bool get hasSections => _starts.isNotEmpty;

  /// Total scroll extent covered by every photo and section in the grid.
  double get totalExtent => _totalExtent;

  /// Number of non-empty sections in the grid.
  int get sectionCount => _starts.length;

  /// Starting scroll offset of [sectionIndex].
  double sectionStart(int sectionIndex) => _starts[sectionIndex];

  /// Ending scroll offset of [sectionIndex].
  double sectionEnd(int sectionIndex) => sectionIndex + 1 < _starts.length
      ? _starts[sectionIndex + 1]
      : _totalExtent;

  /// Index range of sections overlapping `[startOffset, endOffset)`, or null
  /// when there are no sections or nothing overlaps.
  ({int first, int last})? visibleSections(
    double startOffset,
    double endOffset,
  ) {
    if (!hasSections ||
        endOffset <= 0 ||
        startOffset >= _totalExtent ||
        endOffset <= startOffset) {
      return null;
    }
    var first = _sectionAtOffset(startOffset.clamp(0.0, _totalExtent));
    while (sectionEnd(first) <= startOffset && first + 1 < _starts.length) {
      first++;
    }
    var last = endOffset >= _totalExtent
        ? _starts.length - 1
        : _sectionAtOffset(endOffset);
    while (last > first && _starts[last] >= endOffset) {
      last--;
    }
    if (last < first) return null;
    return (first: first, last: last);
  }

  /// The section holding the photo at [index], by binary search.
  int _sectionOfIndex(int index) {
    var low = 0;
    var high = _firsts.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (_firsts[mid] <= index) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// The section whose extent holds [offset], by binary search.
  int _sectionAtOffset(double offset) {
    var low = 0;
    var high = _starts.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (_starts[mid] <= offset) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// How far from the top of the grid to scroll so the row holding the
  /// photo at [index] is the first one in view: just under its section's
  /// pinned header, or at the very top of the grid without sections.
  double scrollOffsetOf(int index) {
    final clamped = index.clamp(0, math.max(0, photoCount - 1)).toInt();
    if (!hasSections) {
      final row = clamped ~/ crossAxisCount;
      return row == 0 ? 0 : gap + row * _stride;
    }
    // Row r sits headerExtent + r strides into its section, and the header
    // pinned over it takes headerExtent of the view, so the two cancel. The
    // first row is shown with its header in place above it.
    final section = _sectionOfIndex(clamped);
    final row = (clamped - _firsts[section]) ~/ crossAxisCount;
    return _starts[section] + row * _stride;
  }

  /// The index of the first photo in the row at the top of the view when the
  /// grid is scrolled [offset] past its top: the row under the pinned
  /// header, or under the top edge without sections.
  int indexAtScrollOffset(double offset) {
    if (photoCount == 0) return 0;
    if (!hasSections) {
      // Half a pixel of slack, so the offset scrollOffsetOf gave lands on
      // its own row whatever the rounding.
      final row = ((offset - gap + 0.5) / _stride).floor();
      return (math.max(0, row) * crossAxisCount).clamp(0, photoCount - 1);
    }
    final section = _sectionAtOffset(offset + 0.5);
    final local = offset - _starts[section];
    final row = ((local + 0.5) / _stride).floor();
    final count = _counts[section];
    return _firsts[section] +
        (math.max(0, row) * crossAxisCount).clamp(0, count - 1);
  }
}
