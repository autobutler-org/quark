import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../layout/quark_split_view.dart';
import 'quark_presentation_view/presentation_nav_bar.dart';
import 'quark_presentation_view/presentation_notes_panel.dart';
import 'quark_presentation_view/presentation_slide_stage.dart';
import 'quark_presentation_view/presentation_thumbnail_strip.dart';
import 'quark_presentation_view/presentation_warnings_banner.dart';

/// A read-only viewer for a slide presentation: one slide at a time on a
/// fitted stage, previous and next navigation with a slide counter, a vertical
/// thumbnail strip on wide viewports, an optional read-only speaker notes
/// panel, and a dismissible notice when parts of the source file could not be
/// shown.
///
/// The widget is purely presentational: the caller builds slide visuals
/// through [slideBuilder] (and optional [thumbnailBuilder]) and owns the
/// active slide index, notes visibility, and loading or error states.
///
/// Key prefixes: `presentation_stage` on the active slide area,
/// `presentation_thumbnail_strip` on the wide side strip,
/// `presentation_thumb_<index>` on each thumbnail (0-based),
/// `presentation_nav_bar`, `presentation_prev`, `presentation_next`,
/// `presentation_counter`, `presentation_notes_toggle`,
/// `presentation_notes_panel`, `presentation_notes_close`,
/// `presentation_warnings_banner`, `presentation_warnings_dismiss`, and
/// `presentation_view_retry`.
///
/// ```dart
/// QuarkPresentationView(
///   slideCount: slides.length,
///   currentIndex: controller.index,
///   slideAspectRatio: presentation.size.aspectRatio,
///   slideBuilder: (context, index) => SlideCanvas.readOnly(
///     slide: slides[index],
///     size: presentation.size,
///   ),
///   speakerNotes: controller.speakerNotes,
///   notesOpen: controller.notesOpen,
///   onToggleNotes: controller.toggleNotes,
///   onSelectSlide: controller.goTo,
/// );
/// ```
class QuarkPresentationView extends StatelessWidget {
  /// Creates a read-only presentation viewer.
  const QuarkPresentationView({
    required this.slideCount,
    required this.currentIndex,
    required this.slideBuilder,
    this.thumbnailBuilder,
    this.slideAspectRatio = 16 / 9,
    this.speakerNotes = '',
    this.notesOpen = false,
    this.onToggleNotes,
    this.onSelectSlide,
    this.onPrevious,
    this.onNext,
    this.warningCount = 0,
    this.warningsDismissed = false,
    this.onDismissWarnings,
    this.isLoading = false,
    this.error,
    this.onRetry,
    super.key,
  });

  /// Total number of slides in the presentation.
  final int slideCount;

  /// The 0-based index of the slide currently shown.
  final int currentIndex;

  /// Width divided by height of each slide.
  final double slideAspectRatio;

  /// Builds the active slide for the given 0-based index.
  final IndexedWidgetBuilder slideBuilder;

  /// Builds a slide thumbnail for the side strip; falls back to [slideBuilder]
  /// when null.
  final IndexedWidgetBuilder? thumbnailBuilder;

  /// Plain-text speaker notes for the active slide.
  final String speakerNotes;

  /// Whether the speaker notes panel is open.
  final bool notesOpen;

  /// Called when the reader toggles the speaker notes panel.
  final VoidCallback? onToggleNotes;

  /// Called when the reader chooses a slide by 0-based index.
  final ValueChanged<int>? onSelectSlide;

  /// Called when stepping to the previous slide; defaults to calling
  /// [onSelectSlide] with `currentIndex - 1` when not on the first slide.
  final VoidCallback? onPrevious;

  /// Called when stepping to the next slide; defaults to calling
  /// [onSelectSlide] with `currentIndex + 1` when not on the last slide.
  final VoidCallback? onNext;

  /// Number of items skipped or simplified when converting the presentation.
  final int warningCount;

  /// Whether the reader dismissed the warnings banner.
  final bool warningsDismissed;

  /// Called when the reader dismisses the warnings banner.
  final VoidCallback? onDismissWarnings;

  /// Whether the presentation is currently loading.
  final bool isLoading;

  /// The caller-composed load error; null when loading succeeded.
  final String? error;

  /// Called when Retry is tapped on an error. Null leaves the button out.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final error = this.error;
    final onRetry = this.onRetry;
    if (isLoading) return const Center(child: QuarkLoader());
    if (error != null) {
      return EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: error,
        action: onRetry == null
            ? null
            : FilledButton(
                key: const ValueKey('presentation_view_retry'),
                onPressed: onRetry,
                child: const Text('Retry'),
              ),
      );
    }
    if (slideCount <= 0) {
      return const EmptyStateWidget(
        icon: QuarkIcons.slideshow_outlined,
        headline: 'This presentation has no slides.',
      );
    }

    final index = currentIndex.clamp(0, slideCount - 1);
    final select = onSelectSlide;
    final prev =
        onPrevious ??
        (index > 0 && select != null ? () => select(index - 1) : null);
    final next =
        onNext ??
        (index < slideCount - 1 && select != null
            ? () => select(index + 1)
            : null);
    final label = 'Slide ${index + 1} of $slideCount';
    final showWarnings = warningCount > 0 && !warningsDismissed;

    return Focus(
      onKeyEvent: (node, event) {
        if (event is KeyUpEvent) return KeyEventResult.ignored;
        final keys = HardwareKeyboard.instance;
        if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
          return KeyEventResult.ignored;
        }
        final action = switch (event.logicalKey) {
          LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.pageUp => prev,
          LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.pageDown => next,
          LogicalKeyboardKey.home when index > 0 && select != null =>
            () => select(0),
          LogicalKeyboardKey.end
              when index < slideCount - 1 && select != null =>
            () => select(slideCount - 1),
          _ => null,
        };
        if (action == null) return KeyEventResult.ignored;
        action();
        return KeyEventResult.handled;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showWarnings)
            PresentationWarningsBanner(
              warningCount: warningCount,
              onDismiss: onDismissWarnings,
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final showStrip =
                    constraints.maxWidth >= QuarkSplitView.collapseBreakpoint;
                final notesMaxHeight = math.min(
                  180.0,
                  math.max(96.0, constraints.maxHeight * 0.35),
                );
                final content = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: PresentationSlideStage(
                        aspectRatio: slideAspectRatio,
                        label: label,
                        onPrevious: prev,
                        onNext: next,
                        child: slideBuilder(context, index),
                      ),
                    ),
                    if (notesOpen)
                      PresentationNotesPanel(
                        notes: speakerNotes,
                        maxHeight: notesMaxHeight,
                        onClose: onToggleNotes,
                      ),
                    PresentationNavBar(
                      currentIndex: index,
                      slideCount: slideCount,
                      notesOpen: notesOpen,
                      onPrevious: prev,
                      onNext: next,
                      onToggleNotes: onToggleNotes,
                    ),
                  ],
                );
                if (!showStrip) return content;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PresentationThumbnailStrip(
                      slideCount: slideCount,
                      currentIndex: index,
                      slideAspectRatio: slideAspectRatio,
                      thumbnailBuilder: thumbnailBuilder ?? slideBuilder,
                      onSelectSlide: select,
                    ),
                    Expanded(child: content),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
