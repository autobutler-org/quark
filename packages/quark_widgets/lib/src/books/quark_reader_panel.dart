import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../layout/quark_app_bar.dart';
import '../layout/quark_display_features.dart';
import '../layout/quark_resizable_pane.dart';
import '../theme/quark_tokens.dart';
import 'quark_reader_panel/reader_panel_header.dart';

/// A book reader's panel beside the page: a bottom sheet on a phone and a
/// side panel on a wide screen, both drawn in the page's layout rather than
/// over it, so the page stays in view and re-lays out as the panel opens.
///
/// Below [QuarkAppBar.compactBreakpoint] wide the panel sits under [page]
/// and takes at most [maxHeightFactor] of the height, so part of the page
/// always shows. From there up it is a [sideWidth] column at the end of the
/// row. While [isOpen] is false only [page] is drawn. Opening and closing
/// the panel keeps [page]'s state, so a book stays where it was. The panel appears and
/// goes without motion, so it needs nothing for reduced motion.
///
/// The panel shows [title] with a close button, and [child] under them;
/// [child] scrolls itself when it can be long. `QuarkReaderSettingsSheet`
/// and `QuarkBookContents` are built on it.
///
/// Key prefixes: `<keyPrefix>_panel` on the panel and `<keyPrefix>_close` on
/// its close button.
///
/// ```dart
/// QuarkReaderPanel(
///   isOpen: controller.contentsOpen,
///   page: QuarkBookView(...),
///   title: 'Contents',
///   keyPrefix: 'book_contents',
///   onClose: controller.closeContents,
///   child: ListView(...),
/// );
/// ```
class QuarkReaderPanel extends StatelessWidget {
  /// Creates the panel beside [page].
  const QuarkReaderPanel({
    required this.isOpen,
    required this.page,
    required this.title,
    required this.onClose,
    required this.child,
    this.keyPrefix = 'reader_panel',
    this.maxHeightFactor = defaultMaxHeightFactor,
    super.key,
  });

  /// The most of the height the panel takes on a phone unless the caller
  /// says otherwise.
  static const double defaultMaxHeightFactor = 0.5;

  /// The most of the height a sheet takes however large the text is, so part
  /// of the page always shows.
  static const double largeTextHeightFactor = 0.9;

  /// [factor] of the height, raised with the reader's text size up to
  /// [largeTextHeightFactor]: at large text a sheet's title and buttons would
  /// otherwise leave no room for what it holds.
  static double heightFactorOf(BuildContext context, double factor) {
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    return (factor * textScale).clamp(
      factor,
      math.max(factor, largeTextHeightFactor),
    );
  }

  /// The panel's width on a wide screen.
  static const double sideWidth = 360;

  /// Whether the panel shows.
  final bool isOpen;

  /// The page beside the panel; it fills whatever the panel leaves.
  final Widget page;

  /// The panel's heading.
  final String title;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  /// What the panel holds, under its heading.
  final Widget child;

  /// The start of the panel's keys.
  final String keyPrefix;

  /// The most of the height the panel takes on a phone, from 0 to 1. Large
  /// text raises it ([heightFactorOf]).
  final double maxHeightFactor;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final features = QuarkDisplayFeatures.of(context);
        final tabletop = features.tabletopSplitFor(
          bodyHeight: constraints.maxHeight,
          bottomInset: MediaQuery.viewInsetsOf(context).bottom,
        );
        final useTabletop =
            tabletop != null &&
            tabletop.topHeight > 0 &&
            tabletop.bottomHeight > 0;
        final verticalSplit = useTabletop
            ? null
            : features.splitFor(
                direction: Directionality.of(context),
                edge: QuarkPaneEdge.end,
                minSeamWidth: 1,
              );
        final compact =
            useTabletop || constraints.maxWidth < QuarkAppBar.compactBreakpoint;
        final divider = BorderSide(color: tokens.border);
        // Its own Material, over the colored box, so a switch or swatch in
        // the panel shows its ink.
        final panel = Material(
          type: MaterialType.transparency,
          child: SafeArea(
            key: ValueKey('${keyPrefix}_panel'),
            top: false,
            bottom: compact,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ReaderPanelHeader(
                  title: title,
                  onClose: onClose,
                  closeKey: ValueKey('${keyPrefix}_close'),
                  showHandle: compact,
                ),
                Flexible(child: child),
              ],
            ),
          ),
        );
        final media = MediaQuery.of(context);
        final pageMedia = !isOpen
            ? media
            : useTabletop
            ? media.removeDisplayFeatures(tabletop.topSubScreen)
            : verticalSplit != null
            ? media.removeDisplayFeatures(verticalSplit.contentSubScreen)
            : media;
        // The page keeps its place in the tree whether the panel is open or
        // not, so opening the panel never rebuilds the page from scratch.
        return Flex(
          direction: compact ? Axis.vertical : Axis.horizontal,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: MediaQuery(data: pageMedia, child: page),
            ),
            if (isOpen && useTabletop) ...[
              SizedBox(height: tabletop.seamHeight),
              SizedBox(
                height: tabletop.bottomHeight,
                child: MediaQuery(
                  data: media.removeDisplayFeatures(tabletop.bottomSubScreen),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: tokens.card,
                      border: Border(top: divider),
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(tokens.radiusLg),
                      ),
                    ),
                    child: panel,
                  ),
                ),
              ),
            ] else if (isOpen && compact)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight:
                      constraints.maxHeight *
                      heightFactorOf(context, maxHeightFactor),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.card,
                    border: Border(top: divider),
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(tokens.radiusLg),
                    ),
                  ),
                  child: panel,
                ),
              )
            else if (isOpen && !compact) ...[
              if (verticalSplit != null && verticalSplit.seamWidth > 1)
                SizedBox(width: verticalSplit.seamWidth),
              SizedBox(
                width: verticalSplit?.paneWidth ?? sideWidth,
                child: MediaQuery(
                  data: verticalSplit == null
                      ? media
                      : media.removeDisplayFeatures(
                          verticalSplit.paneSubScreen,
                        ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: tokens.card,
                      border: BorderDirectional(start: divider),
                    ),
                    child: panel,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
