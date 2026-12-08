import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import 'framed_viewport.dart';

/// Ten years of fake months, newest first, with a busy 2020 and the first
/// six photos of each month on hand, the way a library zoomed out before its
/// pages load looks.
final List<PhotoTimelineMonth> demoTimeline = [
  for (var year = 2025; year >= 2016; year--)
    for (var month = 12; month >= 1; month -= 2)
      PhotoTimelineMonth(
        year: year,
        month: month,
        count: (year == 2020 ? 400 : 60) + month * 3,
        photos: [
          for (var i = 0; i < 6; i++)
            PhotoItem(id: '$year-$month-$i', name: 'IMG_$year$month$i.jpg'),
        ],
      ),
];

/// A stand-in thumbnail, tinted by the photo's id so tiles tell apart.
Widget demoThumbnail(BuildContext context, PhotoItem photo) => ColoredBox(
  color: HSLColor.fromAHSL(
    1,
    (photo.id.hashCode % 360).toDouble(),
    0.25,
    0.55,
  ).toColor(),
);

/// Photos as a page composes them (#4173): a [PhotoZoomView] holding the
/// level the gallery is on, and a [PhotoTimelineScrubber] over the right
/// edge. The gallery is the caller, holding the level and the scrubber's
/// value, and following every level the view asks for. Pinch, or tap a year
/// or a month, to move between levels.
class PhotoTimelineDemo extends StatefulWidget {
  /// Creates the example, logging every callback through [log].
  const PhotoTimelineDemo({
    required this.log,
    this.reduceMotion = false,
    super.key,
  });

  /// The gallery's event panel.
  final void Function(String event) log;

  /// Whether to show the reduced-motion variant, which swaps levels at once.
  final bool reduceMotion;

  @override
  State<PhotoTimelineDemo> createState() => _PhotoTimelineDemoState();
}

class _PhotoTimelineDemoState extends State<PhotoTimelineDemo> {
  PhotoZoomLevel _level = PhotoZoomLevel.days;
  int _value = 0;

  static final List<PhotoItem> _dayPhotos = [
    for (final month in demoTimeline.take(3)) ...month.photos,
  ];

  void _setLevel(PhotoZoomLevel level) {
    widget.log('PhotoZoomView.onLevelChanged(${level.name})');
    setState(() => _level = level);
  }

  @override
  Widget build(BuildContext context) {
    final log = widget.log;
    final sliver = switch (_level) {
      PhotoZoomLevel.years => PhotoYearsView(
        months: demoTimeline,
        crossAxisCount: 3,
        emptyState: const Center(child: Text('No photos yet')),
        thumbnailBuilder: demoThumbnail,
        onYearTap: (year, startIndex) {
          log('PhotoYearsView.onYearTap($year, $startIndex)');
          _setLevel(PhotoZoomLevel.months);
        },
      ),
      PhotoZoomLevel.months => PhotoMonthsView(
        months: demoTimeline,
        crossAxisCount: 6,
        emptyState: const Center(child: Text('No photos yet')),
        thumbnailBuilder: demoThumbnail,
        onMonthTap: (month) {
          log('PhotoMonthsView.onMonthTap(${month.id})');
          _setLevel(PhotoZoomLevel.days);
        },
      ),
      PhotoZoomLevel.days => PhotoGrid(
        photos: _dayPhotos,
        sections: [
          for (final month in demoTimeline.take(3))
            PhotoGridSection(
              id: month.id,
              label: 'Saturday, ${month.label}',
              count: month.photos.length,
            ),
        ],
        crossAxisCount: 4,
        emptyState: const Center(child: Text('No photos yet')),
        thumbnailBuilder: demoThumbnail,
        onTap: (i) => log('PhotoGrid.onTap($i)'),
        onLongPress: (i) => log('PhotoGrid.onLongPress($i)'),
      ),
    };
    return MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(disableAnimations: widget.reduceMotion),
      child: FramedViewport(
        width: 420,
        height: 520,
        child: Stack(
          children: [
            PhotoZoomView(
              level: _level,
              onLevelChanged: _setLevel,
              child: CustomScrollView(slivers: [sliver]),
            ),
            Positioned(
              top: 0,
              right: 0,
              bottom: 0,
              child: PhotoTimelineScrubber(
                months: demoTimeline,
                value: _value,
                onChangeStart: () =>
                    log('PhotoTimelineScrubber.onChangeStart()'),
                onChanged: (index) {
                  log('PhotoTimelineScrubber.onChanged($index)');
                  setState(() => _value = index);
                },
                onChangeEnd: () => log('PhotoTimelineScrubber.onChangeEnd()'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
