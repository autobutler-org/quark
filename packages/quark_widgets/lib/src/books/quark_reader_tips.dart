import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/reader_tap_layout.dart';
import '../models/reader_tip_area.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'quark_reader_tips/reader_tips_appearance_callout.dart';
import 'quark_reader_tips/reader_tips_area_column.dart';
import 'quark_reader_tips/reader_tips_divider.dart';

/// A first-time reading tips overlay drawn over a book, PDF, or comic page
/// (#4916).
///
/// The overlay divides the reading surface into its tap or navigation areas
/// with plain-words labels — by default derived from [tapLayout]
/// ([ReaderTapLayout.standard], [ReaderTapLayout.leftHanded], or
/// [ReaderTapLayout.forwardAnywhere]), or overridden with explicit [areas] for
/// readers with their own controls such as PDFs and comics. When
/// [showAppearanceCallout] is true, an upward arrow at the top right points
/// toward the **Aa** button with [appearanceCalloutLabel].
///
/// One tap anywhere on the overlay calls [onDismiss].
///
/// Under reduced motion (`reduceMotionOf`: `MediaQuery.disableAnimationsOf` or
/// platform `reduceMotion`), the overlay appears and dismisses immediately
/// without fading. With a screen reader on
/// (`MediaQuery.accessibleNavigationOf`), the visual overlay is not shown;
/// instead, [announcementFor] is announced once through
/// `SemanticsService.sendAnnouncement` and [onDismiss] is called so the caller
/// records it as seen.
///
/// Key prefixes: `reader_tips_overlay` on the tappable overlay,
/// `reader_tips_area_<id>` on each area column, `reader_tips_appearance` on
/// the **Aa** callout, and `reader_tips_dismiss_hint` on the dismiss caption.
///
/// ```dart
/// QuarkReaderTips(
///   visible: controller.tipsVisible,
///   tapLayout: settings.tapLayout,
///   onDismiss: controller.dismissReadingTips,
/// );
/// ```
class QuarkReaderTips extends StatefulWidget {
  /// Creates a reading tips overlay that calls [onDismiss] when tapped.
  const QuarkReaderTips({
    required this.onDismiss,
    this.visible = true,
    this.tapLayout = ReaderTapLayout.standard,
    this.areas,
    this.backLabel = defaultBackLabel,
    this.menuLabel = defaultMenuLabel,
    this.forwardLabel = defaultForwardLabel,
    this.showAppearanceCallout = true,
    this.appearanceCalloutLabel = defaultAppearanceCalloutLabel,
    this.dismissHint = defaultDismissHint,
    super.key,
  });

  /// Default label for the area that turns back a page.
  static const String defaultBackLabel = 'Tap here to go back';

  /// Default label for the middle area that toggles the reader bars.
  static const String defaultMenuLabel = 'Tap here for the menu';

  /// Default label for the area that turns forward a page.
  static const String defaultForwardLabel = 'Tap here to go forward';

  /// Default callout text pointing toward the **Aa** button.
  static const String defaultAppearanceCalloutLabel =
      'Change the text size and colors here.';

  /// Default caption explaining that one tap dismisses the overlay.
  static const String defaultDismissHint = 'Tap anywhere to start reading';

  /// Fade duration when reduced motion is off.
  static const Duration fadeDuration = Duration(milliseconds: 200);

  /// Called when the reader taps anywhere on the overlay, or after the screen
  /// reader announcement has been sent in accessible navigation mode.
  final VoidCallback onDismiss;

  /// Whether the tips overlay is shown.
  final bool visible;

  /// Tap-area layout used to build the default three columns when [areas] is
  /// null.
  final ReaderTapLayout tapLayout;

  /// Explicit areas to display across the reading surface; when null, the
  /// areas are built from [tapLayout] using [backLabel], [menuLabel], and
  /// [forwardLabel].
  final List<ReaderTipArea>? areas;

  /// Label for the back-page area when using [tapLayout].
  final String backLabel;

  /// Label for the center menu area when using [tapLayout].
  final String menuLabel;

  /// Label for the forward-page area when using [tapLayout].
  final String forwardLabel;

  /// Whether to show the upward arrow callout pointing at the **Aa** button.
  final bool showAppearanceCallout;

  /// Callout copy shown when [showAppearanceCallout] is true.
  final String appearanceCalloutLabel;

  /// Caption at the bottom letting the reader know one tap dismisses the tips.
  final String dismissHint;

  /// Builds the three tap-area columns corresponding to [tapLayout].
  static List<ReaderTipArea> areasFor({
    ReaderTapLayout tapLayout = ReaderTapLayout.standard,
    String backLabel = defaultBackLabel,
    String menuLabel = defaultMenuLabel,
    String forwardLabel = defaultForwardLabel,
  }) {
    final backIcon = QuarkIcons.chevron_left;
    final menuIcon = QuarkIcons.menu;
    final forwardIcon = QuarkIcons.chevron_right;
    return switch (tapLayout) {
      ReaderTapLayout.standard => [
        ReaderTipArea(
          id: 'left',
          regionLabel: 'Left side',
          label: backLabel,
          icon: backIcon,
        ),
        ReaderTipArea(
          id: 'center',
          regionLabel: 'Middle',
          label: menuLabel,
          icon: menuIcon,
        ),
        ReaderTipArea(
          id: 'right',
          regionLabel: 'Right side',
          label: forwardLabel,
          icon: forwardIcon,
        ),
      ],
      ReaderTapLayout.leftHanded => [
        ReaderTipArea(
          id: 'left',
          regionLabel: 'Left side',
          label: forwardLabel,
          icon: forwardIcon,
        ),
        ReaderTipArea(
          id: 'center',
          regionLabel: 'Middle',
          label: menuLabel,
          icon: menuIcon,
        ),
        ReaderTipArea(
          id: 'right',
          regionLabel: 'Right side',
          label: backLabel,
          icon: backIcon,
        ),
      ],
      ReaderTapLayout.forwardAnywhere => [
        ReaderTipArea(
          id: 'left',
          regionLabel: 'Left side',
          label: forwardLabel,
          icon: forwardIcon,
        ),
        ReaderTipArea(
          id: 'center',
          regionLabel: 'Middle',
          label: menuLabel,
          icon: menuIcon,
        ),
        ReaderTipArea(
          id: 'right',
          regionLabel: 'Right side',
          label: forwardLabel,
          icon: forwardIcon,
        ),
      ],
    };
  }

  /// Plain-words summary of the reading areas and optional **Aa** button,
  /// spoken once by a screen reader instead of showing the visual overlay.
  static String announcementFor({
    ReaderTapLayout tapLayout = ReaderTapLayout.standard,
    List<ReaderTipArea>? areas,
    String backLabel = defaultBackLabel,
    String menuLabel = defaultMenuLabel,
    String forwardLabel = defaultForwardLabel,
    bool showAppearanceCallout = true,
    String appearanceCalloutLabel = defaultAppearanceCalloutLabel,
  }) {
    final resolved =
        areas ??
        areasFor(
          tapLayout: tapLayout,
          backLabel: backLabel,
          menuLabel: menuLabel,
          forwardLabel: forwardLabel,
        );
    String sentence(String text) {
      final trimmed = text.trim();
      if (trimmed.isEmpty) return '';
      return trimmed.endsWith('.') ? trimmed : '$trimmed.';
    }

    final parts = <String>[
      for (final area in resolved)
        if (area.regionLabel case final region? when region.isNotEmpty)
          sentence('$region: ${area.label}')
        else
          sentence(area.label),
      if (showAppearanceCallout)
        sentence('Text and page button: $appearanceCalloutLabel'),
    ];
    return parts.where((part) => part.isNotEmpty).join(' ');
  }

  @override
  State<QuarkReaderTips> createState() => _QuarkReaderTipsState();
}

class _QuarkReaderTipsState extends State<QuarkReaderTips>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: QuarkReaderTips.fadeDuration,
  )..addStatusListener(_onAnimationStatus);

  bool _initialized = false;
  bool _reduceMotion = false;
  bool _announced = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync(initial: !_initialized);
    _initialized = true;
  }

  @override
  void didUpdateWidget(QuarkReaderTips oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.visible) {
      _announced = false;
    }
    if (oldWidget.visible != widget.visible) {
      _sync(initial: false);
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (!mounted) return;
    setState(() => _sync(initial: false));
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {});
    }
  }

  void _sync({required bool initial}) {
    final reduce = reduceMotionOf(context);
    final accessible = MediaQuery.accessibleNavigationOf(context);
    _reduceMotion = reduce;

    if (accessible) {
      _controller.value = 0;
      if (widget.visible && !_announced) {
        _announced = true;
        _scheduleAnnouncement();
      }
      return;
    }

    if (widget.visible) {
      if (reduce) {
        _controller.value = 1;
      } else if (initial || _controller.status != AnimationStatus.forward) {
        _controller.forward();
      }
    } else {
      if (reduce || _controller.value == 0) {
        _controller.value = 0;
      } else if (_controller.status != AnimationStatus.reverse) {
        _controller.reverse();
      }
    }
  }

  void _scheduleAnnouncement() {
    final message = QuarkReaderTips.announcementFor(
      tapLayout: widget.tapLayout,
      areas: widget.areas,
      backLabel: widget.backLabel,
      menuLabel: widget.menuLabel,
      forwardLabel: widget.forwardLabel,
      showAppearanceCallout: widget.showAppearanceCallout,
      appearanceCalloutLabel: widget.appearanceCalloutLabel,
    );
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.visible) return;
      if (!MediaQuery.accessibleNavigationOf(context)) return;
      unawaited(
        SemanticsService.sendAnnouncement(
          View.of(context),
          message,
          Directionality.of(context),
        ),
      );
      widget.onDismiss();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.accessibleNavigationOf(context)) {
      return const SizedBox.shrink();
    }
    if (!widget.visible && _controller.isDismissed) {
      return const SizedBox.shrink();
    }

    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final resolvedAreas =
        widget.areas ??
        QuarkReaderTips.areasFor(
          tapLayout: widget.tapLayout,
          backLabel: widget.backLabel,
          menuLabel: widget.menuLabel,
          forwardLabel: widget.forwardLabel,
        );

    final overlay = IgnorePointer(
      ignoring: !widget.visible,
      child: Semantics(
        container: true,
        button: true,
        label: 'Reading tips',
        hint: widget.dismissHint,
        onTap: widget.onDismiss,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: const ValueKey('reader_tips_overlay'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onDismiss,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.background.withValues(alpha: 0.92),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.showAppearanceCallout)
                    Align(
                      alignment: AlignmentDirectional.topEnd,
                      child: ReaderTipsAppearanceCallout(
                        key: const ValueKey('reader_tips_appearance'),
                        label: widget.appearanceCalloutLabel,
                      ),
                    ),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < resolvedAreas.length; i++) ...[
                          if (i > 0) const ReaderTipsDivider(),
                          Expanded(
                            flex: resolvedAreas[i].flex,
                            child: ReaderTipsAreaColumn(
                              key: ValueKey(
                                'reader_tips_area_${resolvedAreas[i].id}',
                              ),
                              area: resolvedAreas[i],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      tokens.spacingMd,
                      tokens.spacingSm,
                      tokens.spacingMd,
                      tokens.spacingLg,
                    ),
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: tokens.card,
                          border: Border.all(color: tokens.border),
                          borderRadius: BorderRadius.circular(tokens.radiusLg),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.spacingMd,
                            vertical: tokens.spacingSm,
                          ),
                          child: Text(
                            widget.dismissHint,
                            key: const ValueKey('reader_tips_dismiss_hint'),
                            textAlign: TextAlign.center,
                            style: textTheme.bodySmall?.copyWith(
                              color: tokens.secondaryForeground,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (_reduceMotion) return overlay;
    return FadeTransition(opacity: _controller, child: overlay);
  }
}
