import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/photo_grid_section.dart';
import 'photo_grid_geometry.dart';
import 'photo_grid_section_header.dart';

/// A non-empty [PhotoGridSection] paired with the starting photo index [first].
typedef PhotoGridSectionSlice = ({PhotoGridSection section, int first});

/// Builds only the [PhotoGridSectionSlice]s inside the current viewport plus
/// cache extent, replacing off-screen sections with exact-height
/// [_SliverSpacer] slivers computed from [PhotoGridGeometry].
class LazySectionedPhotoGrid extends StatefulWidget {
  /// Creates a lazy sectioned sliver grid.
  const LazySectionedPhotoGrid({
    required this.sections,
    required this.crossAxisCount,
    required this.gap,
    required this.headerExtent,
    required this.photoCount,
    required this.hasMore,
    required this.loadingMore,
    required this.gridDelegate,
    required this.tileBuilder,
    super.key,
  });

  /// Non-empty sections to lay out, in order.
  final List<PhotoGridSectionSlice> sections;

  /// Columns per row.
  final int crossAxisCount;

  /// Spacing around and between tiles.
  final double gap;

  /// Pre-measured extent of a single [PhotoGridSectionHeader].
  final double headerExtent;

  /// Total photos summed across [sections].
  final int photoCount;

  /// Whether a trailing loading indicator follows the grid.
  final bool hasMore;

  /// Widget placed after the last section while [hasMore] is true.
  final Widget loadingMore;

  /// Grid delegate shared across every mounted section's `SliverGrid`.
  final SliverGridDelegate gridDelegate;

  /// Builds the tile widget for whole-grid photo index [index].
  final Widget Function(int index) tileBuilder;

  @override
  State<LazySectionedPhotoGrid> createState() => _LazySectionedPhotoGridState();
}

class _LazySectionedPhotoGridState extends State<LazySectionedPhotoGrid> {
  PhotoGridGeometry? _geometry;
  double? _geometryCrossAxisExtent;

  Widget? _cachedSliver;
  ({int first, int last})? _cachedWindow;
  bool _cachedHadWindow = false;
  double? _cachedSliverExtent;

  /// The built sections of [_cachedWindow] by index. A section that stays in
  /// the window keeps its widget, so scrolling another one in does not rebuild
  /// its tiles (#5785).
  Map<int, Widget> _cachedSections = const {};

  @override
  void didUpdateWidget(LazySectionedPhotoGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    _cachedSliver = null;
    _cachedSections = const {};
    if (oldWidget.crossAxisCount != widget.crossAxisCount ||
        oldWidget.gap != widget.gap ||
        oldWidget.headerExtent != widget.headerExtent ||
        oldWidget.photoCount != widget.photoCount ||
        !_sameSectionCounts(oldWidget.sections, widget.sections)) {
      _geometry = null;
      _geometryCrossAxisExtent = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cachedSliver = null;
    _cachedSections = const {};
  }

  static bool _sameSectionCounts(
    List<PhotoGridSectionSlice> a,
    List<PhotoGridSectionSlice> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].section.count != b[i].section.count) return false;
    }
    return true;
  }

  PhotoGridGeometry _geometryFor(double crossAxisExtent) {
    if (_geometry != null && _geometryCrossAxisExtent == crossAxisExtent) {
      return _geometry!;
    }
    _geometryCrossAxisExtent = crossAxisExtent;
    return _geometry = PhotoGridGeometry(
      crossAxisExtent: crossAxisExtent,
      crossAxisCount: widget.crossAxisCount,
      gap: widget.gap,
      headerExtent: widget.headerExtent,
      photoCount: widget.photoCount,
      sectionCounts: [for (final s in widget.sections) s.section.count],
    );
  }

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(builder: _buildSliver);
  }

  Widget _buildSliver(BuildContext context, SliverConstraints constraints) {
    final crossAxisExtent = constraints.crossAxisExtent;
    final geometry = _geometryFor(crossAxisExtent);
    final totalExtent = geometry.totalExtent;
    final cacheStart = (constraints.scrollOffset + constraints.cacheOrigin)
        .clamp(0.0, totalExtent);
    final cacheEnd =
        (constraints.scrollOffset +
                constraints.cacheOrigin +
                constraints.remainingCacheExtent)
            .clamp(0.0, totalExtent);
    final window = constraints.remainingCacheExtent <= 0
        ? null
        : geometry.visibleSections(cacheStart, cacheEnd);
    final hasWindow = window != null;

    if (_cachedSliver != null &&
        _cachedSliverExtent == crossAxisExtent &&
        _cachedHadWindow == hasWindow &&
        _cachedWindow == window) {
      return _cachedSliver!;
    }

    _cachedSliverExtent = crossAxisExtent;
    _cachedHadWindow = hasWindow;
    _cachedWindow = window;

    final sections = _cachedSections = {
      if (window != null)
        for (var s = window.first; s <= window.last; s++)
          s: _cachedSections[s] ?? _buildSection(widget.sections[s]),
    };

    final slivers = <Widget>[
      if (window == null) ...[
        if (totalExtent > 0)
          _SliverSpacer(
            key: const ValueKey('photo_grid_leading_spacer'),
            extent: totalExtent,
          ),
      ] else ...[
        if (math.max(0.0, geometry.sectionStart(window.first)) > 0)
          _SliverSpacer(
            key: const ValueKey('photo_grid_leading_spacer'),
            extent: math.max(0.0, geometry.sectionStart(window.first)),
          ),
        ...sections.values,
        if (math.max(0.0, totalExtent - geometry.sectionEnd(window.last)) > 0)
          _SliverSpacer(
            key: const ValueKey('photo_grid_trailing_spacer'),
            extent: math.max(
              0.0,
              totalExtent - geometry.sectionEnd(window.last),
            ),
          ),
      ],
      if (widget.hasMore)
        SliverToBoxAdapter(
          key: const ValueKey('photo_grid_loading_more_sliver'),
          child: widget.loadingMore,
        ),
    ];

    return _cachedSliver = SliverMainAxisGroup(slivers: slivers);
  }

  Widget _buildSection(PhotoGridSectionSlice slice) {
    return SliverMainAxisGroup(
      key: ValueKey('photo_grid_group_${slice.section.id}_${slice.first}'),
      slivers: [
        PinnedHeaderSliver(
          child: PhotoGridSectionHeader(
            key: ValueKey('photo_grid_section_${slice.section.id}'),
            label: slice.section.label,
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(widget.gap, 0, widget.gap, widget.gap),
          sliver: SliverGrid(
            gridDelegate: widget.gridDelegate,
            delegate: SliverChildBuilderDelegate(
              (context, i) => widget.tileBuilder(slice.first + i),
              childCount: slice.section.count,
            ),
          ),
        ),
      ],
    );
  }
}

class _SliverSpacer extends LeafRenderObjectWidget {
  const _SliverSpacer({required this.extent, super.key});

  final double extent;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderSliverSpacer(extent: extent);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSliverSpacer renderObject,
  ) {
    renderObject.extent = extent;
  }
}

class _RenderSliverSpacer extends RenderSliver {
  _RenderSliverSpacer({required double extent}) : _extent = extent;

  double _extent;
  set extent(double value) {
    if (_extent == value) return;
    _extent = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final paintExtent = calculatePaintOffset(
      constraints,
      from: 0.0,
      to: _extent,
    );
    final cacheExtent = calculateCacheOffset(
      constraints,
      from: 0.0,
      to: _extent,
    );
    geometry = SliverGeometry(
      scrollExtent: _extent,
      paintExtent: paintExtent,
      maxPaintExtent: _extent,
      cacheExtent: cacheExtent,
    );
  }
}
