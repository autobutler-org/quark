import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/feeds_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Responsive multi-pane layout for [FeedsPage] (#3716).
///
/// Above [QuarkSplitView.collapseBreakpoint] (`900dp`), shows the resizable
/// library sidebar, entry list pane, and article reader side by side. Below
/// `900dp`, switches to single-pane drill-down navigation (`library` ->
/// `entries` -> `article`) wired to system back navigation via [PopScope].
class FeedsLayout extends StatelessWidget {
  /// Creates the responsive feed reader layout.
  const FeedsLayout({
    required this.narrowPane,
    required this.libraryWidth,
    required this.entriesWidth,
    required this.isSidebarCollapsed,
    required this.onLibraryWidthChanged,
    required this.onEntriesWidthChanged,
    required this.onSidebarCollapsedChanged,
    required this.onBackToEntries,
    required this.onBackToLibrary,
    required this.library,
    required this.entries,
    required this.article,
    super.key,
  });

  /// Active pane when the viewport is narrower than `900dp`.
  final FeedNarrowPane narrowPane;

  /// Current width of the wide-mode library sidebar.
  final double libraryWidth;

  /// Current width of the wide-mode entry list pane.
  final double entriesWidth;

  /// Whether the wide-mode library sidebar is collapsed.
  final bool isSidebarCollapsed;

  /// Called when the user drags the library resize handle.
  final ValueChanged<double> onLibraryWidthChanged;

  /// Called when the user drags the entry-list resize handle.
  final ValueChanged<double> onEntriesWidthChanged;

  /// Called when the library sidebar collapses or expands.
  final ValueChanged<bool> onSidebarCollapsedChanged;

  /// Navigates from the article view back to the entry list on narrow screens.
  final VoidCallback onBackToEntries;

  /// Navigates from the entry list back to the library on narrow screens.
  final VoidCallback onBackToLibrary;

  /// Library pane widget.
  final Widget library;

  /// Entry list pane widget.
  final Widget entries;

  /// Article reader pane widget.
  final Widget article;

  @override
  Widget build(BuildContext context) {
    if (!QuarkSplitView.isCollapsed(context)) {
      final split = QuarkDisplayFeatures.of(
        context,
      ).splitFor(direction: Directionality.of(context));
      if (split != null) {
        const handle = QuarkResizablePane.handleWidth;
        if (isSidebarCollapsed) {
          final entriesSpan = math.max(0.0, split.paneWidth - handle);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              QuarkResizablePane(
                id: 'feeds_library',
                semanticLabel: 'Resize feed library',
                width: libraryWidth,
                defaultWidth: 256,
                minWidth: 200,
                maxWidth: 360,
                maxFraction: 0.28,
                isCollapsed: true,
                onWidthChanged: onLibraryWidthChanged,
                onCollapsedChanged: onSidebarCollapsedChanged,
                child: library,
              ),
              QuarkResizablePane(
                id: 'feeds_entries',
                semanticLabel: 'Resize article list',
                width: entriesSpan,
                defaultWidth: 340,
                minWidth: 0,
                maxWidth: double.infinity,
                maxFraction: 1,
                seamWidth: split.seamWidth,
                onWidthChanged: onEntriesWidthChanged,
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  split.paneSubScreen,
                  child: entries,
                ),
              ),
              Expanded(
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  split.contentSubScreen,
                  child: article,
                ),
              ),
            ],
          );
        }
        if (split.paneWidth >= 380) {
          final available = math.max(0.0, split.paneWidth - handle);
          final prefTotal = math.max(1.0, libraryWidth + entriesWidth);
          final resolvedLibrary = (available * (libraryWidth / prefTotal))
              .roundToDouble()
              .clamp(160.0, math.max(160.0, available - 200.0))
              .toDouble();
          final resolvedEntries = math.max(0.0, available - resolvedLibrary);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              QuarkResizablePane(
                id: 'feeds_library',
                semanticLabel: 'Resize feed library',
                width: resolvedLibrary,
                defaultWidth: 256,
                minWidth: 0,
                maxWidth: double.infinity,
                maxFraction: 1,
                onWidthChanged: onLibraryWidthChanged,
                onCollapsedChanged: onSidebarCollapsedChanged,
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  split.paneSubScreen,
                  child: library,
                ),
              ),
              QuarkResizablePane(
                id: 'feeds_entries',
                semanticLabel: 'Resize article list',
                width: resolvedEntries,
                defaultWidth: 340,
                minWidth: 0,
                maxWidth: double.infinity,
                maxFraction: 1,
                seamWidth: split.seamWidth,
                onWidthChanged: onEntriesWidthChanged,
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  split.paneSubScreen,
                  child: entries,
                ),
              ),
              Expanded(
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  split.contentSubScreen,
                  child: article,
                ),
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QuarkResizablePane(
              id: 'feeds_library',
              semanticLabel: 'Resize feed library',
              width: split.paneWidth,
              defaultWidth: 256,
              minWidth: 0,
              maxWidth: double.infinity,
              maxFraction: 1,
              seamWidth: split.seamWidth,
              onWidthChanged: onLibraryWidthChanged,
              onCollapsedChanged: onSidebarCollapsedChanged,
              child: QuarkDisplayFeatures.scopeToSubScreen(
                context,
                split.paneSubScreen,
                child: library,
              ),
            ),
            Expanded(
              child: QuarkDisplayFeatures.scopeToSubScreen(
                context,
                split.contentSubScreen,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    QuarkResizablePane(
                      id: 'feeds_entries',
                      semanticLabel: 'Resize article list',
                      width: entriesWidth,
                      defaultWidth: 340,
                      minWidth: 220,
                      maxWidth: 460,
                      maxFraction: 0.45,
                      onWidthChanged: onEntriesWidthChanged,
                      child: entries,
                    ),
                    Expanded(child: article),
                  ],
                ),
              ),
            ),
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QuarkResizablePane(
            id: 'feeds_library',
            semanticLabel: 'Resize feed library',
            width: libraryWidth,
            defaultWidth: 256,
            minWidth: 200,
            maxWidth: 360,
            maxFraction: 0.28,
            isCollapsed: isSidebarCollapsed,
            onWidthChanged: onLibraryWidthChanged,
            onCollapsedChanged: onSidebarCollapsedChanged,
            child: library,
          ),
          QuarkResizablePane(
            id: 'feeds_entries',
            semanticLabel: 'Resize article list',
            width: entriesWidth,
            defaultWidth: 340,
            minWidth: 260,
            maxWidth: 460,
            maxFraction: 0.38,
            onWidthChanged: onEntriesWidthChanged,
            child: entries,
          ),
          Expanded(child: article),
        ],
      );
    }

    return PopScope(
      canPop: narrowPane == FeedNarrowPane.library,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        switch (narrowPane) {
          case FeedNarrowPane.article:
            onBackToEntries();
          case FeedNarrowPane.entries:
            onBackToLibrary();
          case FeedNarrowPane.library:
            break;
        }
      },
      child: switch (narrowPane) {
        FeedNarrowPane.library => library,
        FeedNarrowPane.entries => entries,
        FeedNarrowPane.article => article,
      },
    );
  }
}
