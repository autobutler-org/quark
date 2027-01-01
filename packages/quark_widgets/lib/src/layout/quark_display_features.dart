import 'dart:math' as math;
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/widgets.dart';

import 'quark_resizable_pane.dart';

/// Geometry for aligning a start- or end-edge split pane around a vertical
/// hinge or half-opened book fold.
typedef QuarkVerticalHingeSplit = ({
  double paneWidth,
  double seamWidth,
  Rect paneSubScreen,
  Rect contentSubScreen,
});

/// Geometry for splitting a bottom-anchored body across a horizontal hinge or
/// half-opened tabletop fold.
typedef QuarkTabletopSplit = ({
  double topHeight,
  double seamHeight,
  double bottomHeight,
  Rect topSubScreen,
  Rect bottomSubScreen,
});

/// Reads `MediaQuery.displayFeaturesOf` to expose physical hinges and
/// half-opened foldable postures (book and tabletop) (#6047).
///
/// A display feature separates the screen when it is a physical
/// [DisplayFeatureType.hinge], or a [DisplayFeatureType.fold] that either is
/// bent ([DisplayFeatureState.postureHalfOpened]) or occupies non-zero screen
/// area. Camera cutouts ([DisplayFeatureType.cutout]) and flat zero-width
/// creases do not separate panes.
///
/// ```dart
/// final features = QuarkDisplayFeatures.of(context);
/// final split = features.splitFor(direction: Directionality.of(context));
/// ```
@immutable
class QuarkDisplayFeatures {
  /// Creates resolved display-feature posture and bounds for [screenSize].
  const QuarkDisplayFeatures({
    required this.screenSize,
    this.verticalHingeBounds,
    this.horizontalHingeBounds,
    this.horizontalTabletopBounds,
    this.isBookPosture = false,
    this.separatingBounds = const [],
  });

  /// Tolerance in logical pixels when checking whether a display feature spans
  /// the full width or height of [screenSize].
  static const double _edgeTolerance = 0.5;

  /// Resolves the active separating hinges and foldable postures from
  /// [MediaQuery.sizeOf] and [MediaQuery.displayFeaturesOf].
  static QuarkDisplayFeatures of(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final features = MediaQuery.displayFeaturesOf(context);
    if (features.isEmpty || size.isEmpty) {
      return QuarkDisplayFeatures(screenSize: size);
    }

    DisplayFeature? vertical;
    DisplayFeature? horizontal;
    final separating = <Rect>[];

    for (final feature in features) {
      if (!isSeparating(feature)) continue;
      final bounds = feature.bounds;
      final spansHeight =
          bounds.top <= _edgeTolerance &&
          bounds.bottom >= size.height - _edgeTolerance &&
          bounds.left > 0 &&
          bounds.right < size.width &&
          bounds.height >= bounds.width;
      final spansWidth =
          bounds.left <= _edgeTolerance &&
          bounds.right >= size.width - _edgeTolerance &&
          bounds.top > 0 &&
          bounds.bottom < size.height &&
          bounds.width >= bounds.height;
      if (spansHeight) {
        vertical ??= feature;
        separating.add(bounds);
      } else if (spansWidth) {
        horizontal ??= feature;
        separating.add(bounds);
      }
    }

    final horizontalBounds = horizontal?.bounds;
    final isTabletop =
        horizontal?.state == DisplayFeatureState.postureHalfOpened;
    return QuarkDisplayFeatures(
      screenSize: size,
      verticalHingeBounds: vertical?.bounds,
      horizontalHingeBounds: horizontalBounds,
      horizontalTabletopBounds: isTabletop ? horizontalBounds : null,
      isBookPosture: vertical?.state == DisplayFeatureState.postureHalfOpened,
      separatingBounds: separating,
    );
  }

  /// Whether [feature] divides the display into separate panes.
  static bool isSeparating(DisplayFeature feature) => switch (feature.type) {
    DisplayFeatureType.hinge => true,
    DisplayFeatureType.fold =>
      feature.state == DisplayFeatureState.postureHalfOpened ||
          feature.bounds.shortestSide > 0,
    DisplayFeatureType.cutout || DisplayFeatureType.unknown => false,
  };

  /// Bounds of the vertical separating hinge/fold under [context], or null.
  static Rect? verticalHingeOf(BuildContext context) =>
      of(context).verticalHingeBounds;

  /// Bounds of the horizontal separating hinge/fold under [context], or null.
  static Rect? horizontalHingeOf(BuildContext context) =>
      of(context).horizontalHingeBounds;

  /// Bounds of a half-opened horizontal tabletop fold under [context], or null.
  static Rect? horizontalTabletopOf(BuildContext context) =>
      of(context).horizontalTabletopBounds;

  /// Wraps [child] in a [MediaQuery] whose display features and opposite-edge
  /// paddings have been scoped to [subScreen].
  static Widget scopeToSubScreen(
    BuildContext context,
    Rect subScreen, {
    required Widget child,
  }) => MediaQuery(
    data: MediaQuery.of(context).removeDisplayFeatures(subScreen),
    child: child,
  );

  /// The full window size from [MediaQuery.sizeOf].
  final Size screenSize;

  /// Bounds of a vertical separating hinge or book fold, or null when absent.
  final Rect? verticalHingeBounds;

  /// Bounds of a horizontal separating hinge or tabletop fold, or null when
  /// absent.
  final Rect? horizontalHingeBounds;

  /// Bounds of a half-opened horizontal tabletop fold
  /// ([DisplayFeatureState.postureHalfOpened]), or null when not in tabletop
  /// posture.
  final Rect? horizontalTabletopBounds;

  /// True when a vertical hinge/fold is in
  /// [DisplayFeatureState.postureHalfOpened].
  final bool isBookPosture;

  /// All full-span separating hinge/fold rectangles in [screenSize].
  final List<Rect> separatingBounds;

  /// Whether a vertical separating hinge or book fold is present.
  bool get hasVerticalHinge => verticalHingeBounds != null;

  /// Whether a horizontal separating hinge or tabletop fold is present.
  bool get hasHorizontalHinge => horizontalHingeBounds != null;

  /// Whether the display is in a half-opened horizontal tabletop posture.
  bool get isTabletop => horizontalTabletopBounds != null;

  /// Computes pane and seam widths so a pane on [edge] aligns its divider with
  /// [verticalHingeBounds] without placing content across the hinge.
  ///
  /// Returns null when no vertical separating hinge is present.
  QuarkVerticalHingeSplit? splitFor({
    required TextDirection direction,
    QuarkPaneEdge edge = QuarkPaneEdge.start,
    double minSeamWidth = QuarkResizablePane.handleWidth,
  }) {
    final hinge = verticalHingeBounds;
    if (hinge == null || screenSize.width <= 0) return null;
    final desiredSeam = math.max(hinge.width, minSeamWidth);
    final seamLeft = (hinge.center.dx - desiredSeam / 2).clamp(
      0.0,
      screenSize.width,
    );
    final seamRight = (seamLeft + desiredSeam).clamp(
      seamLeft,
      screenSize.width,
    );
    final leftSubScreen = Rect.fromLTRB(0, 0, seamLeft, screenSize.height);
    final rightSubScreen = Rect.fromLTRB(
      seamRight,
      0,
      screenSize.width,
      screenSize.height,
    );
    final paneOnLeft =
        (edge == QuarkPaneEdge.start) == (direction == TextDirection.ltr);
    final paneSubScreen = paneOnLeft ? leftSubScreen : rightSubScreen;
    final contentSubScreen = paneOnLeft ? rightSubScreen : leftSubScreen;
    return (
      paneWidth: paneSubScreen.width,
      seamWidth: seamRight - seamLeft,
      paneSubScreen: paneSubScreen,
      contentSubScreen: contentSubScreen,
    );
  }

  /// Splits a bottom-anchored body of [bodyHeight] (resting above
  /// [bottomInset], such as the keyboard) into top and bottom sub-screens
  /// separated by [horizontalHingeBounds].
  ///
  /// Returns null when no horizontal hinge intersects the body.
  QuarkTabletopSplit? tabletopSplitFor({
    required double bodyHeight,
    double bottomInset = 0,
    double minSeamHeight = 0,
  }) {
    final hinge = horizontalHingeBounds;
    if (hinge == null || !bodyHeight.isFinite || bodyHeight <= 0) return null;
    final desiredSeam = math.max(hinge.height, minSeamHeight);
    final seamTop = (hinge.center.dy - desiredSeam / 2).clamp(
      0.0,
      screenSize.height,
    );
    final seamBottom = (seamTop + desiredSeam).clamp(
      seamTop,
      screenSize.height,
    );
    final bodyBottom = (screenSize.height - bottomInset).clamp(
      0.0,
      screenSize.height,
    );
    final bodyTop = (bodyBottom - bodyHeight).clamp(0.0, bodyBottom);
    if (seamBottom <= bodyTop || seamTop >= bodyBottom) return null;

    final topHeight = (seamTop - bodyTop).clamp(0.0, bodyHeight);
    final clampedSeamBottom = seamBottom.clamp(bodyTop, bodyBottom);
    final actualSeam = (clampedSeamBottom - (bodyTop + topHeight)).clamp(
      0.0,
      bodyHeight - topHeight,
    );
    final bottomHeight = math.max(0.0, bodyHeight - topHeight - actualSeam);
    return (
      topHeight: topHeight,
      seamHeight: actualSeam,
      bottomHeight: bottomHeight,
      topSubScreen: Rect.fromLTRB(0, 0, screenSize.width, seamTop),
      bottomSubScreen: Rect.fromLTRB(
        0,
        seamBottom,
        screenSize.width,
        screenSize.height,
      ),
    );
  }

  /// Anchor point that places a modal bottom sheet in the lower sub-screen when
  /// a horizontal tabletop fold is present, or null for the default start
  /// sub-screen.
  Offset? bottomSheetAnchor(TextDirection direction) {
    if (horizontalHingeBounds == null) return null;
    return Offset(
      direction == TextDirection.rtl ? screenSize.width : 0,
      screenSize.height,
    );
  }

  /// Anchor point that places an end-edge side panel on the trailing
  /// sub-screen.
  Offset sidePanelAnchor(TextDirection direction) =>
      Offset(direction == TextDirection.rtl ? 0 : screenSize.width, 0);

  /// Constrains [child] to the sub-screen closest to [anchorPoint] across all
  /// [separatingBounds], including zero-width physical hinges that stock
  /// [DisplayFeatureSubScreen] skips.
  Widget avoidSubScreen(
    BuildContext context, {
    required Widget child,
    Offset? anchorPoint,
  }) {
    if (separatingBounds.isEmpty || screenSize.isEmpty) return child;
    final fullBounds = Offset.zero & screenSize;
    final subScreens = DisplayFeatureSubScreen.subScreensInBounds(
      fullBounds,
      separatingBounds,
    ).toList();
    if (subScreens.isEmpty) return child;

    final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
    final rawAnchor =
        anchorPoint ??
        (direction == TextDirection.rtl
            ? Offset(screenSize.width, 0)
            : Offset.zero);
    final resolved = Offset(
      rawAnchor.dx.clamp(0.0, screenSize.width),
      rawAnchor.dy.clamp(0.0, screenSize.height),
    );

    var chosen = subScreens.first;
    var bestDistance = _distanceToRect(resolved, chosen);
    for (final candidate in subScreens.skip(1)) {
      final distance = _distanceToRect(resolved, candidate);
      if (distance < bestDistance) {
        chosen = candidate;
        bestDistance = distance;
      }
    }
    if (chosen == fullBounds) return child;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        chosen.left,
        chosen.top,
        math.max(0.0, screenSize.width - chosen.right),
        math.max(0.0, screenSize.height - chosen.bottom),
      ),
      child: scopeToSubScreen(context, chosen, child: child),
    );
  }

  static double _distanceToRect(Offset point, Rect rect) {
    final dx = point.dx < rect.left
        ? rect.left - point.dx
        : point.dx > rect.right
        ? point.dx - rect.right
        : 0.0;
    final dy = point.dy < rect.top
        ? rect.top - point.dy
        : point.dy > rect.bottom
        ? point.dy - rect.bottom
        : 0.0;
    return math.sqrt(dx * dx + dy * dy);
  }
}
