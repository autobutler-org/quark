import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// A small window that floats over the pages, showing [child] with buttons
/// under it to play or pause, move, expand and close.
///
/// Lay it over the whole area it may move in; everything around the window
/// lets touches through. It starts at the top right and can be dragged by its
/// picture. The move button takes it from corner to corner, for a keyboard or
/// a screen reader. It always stays inside the area, below a page's app bar,
/// and clear of the safe area and the on-screen keyboard, and it shrinks when
/// what is left is smaller than it is. A tap on the picture expands it.
///
/// [child] is any picture, such as a video or a camera. An [error] takes its
/// place. Nothing in it animates.
///
/// Key prefixes: `floating_window` on the window, `floating_window_picture` on
/// the picture, and `floating_window_play`, `floating_window_move`,
/// `floating_window_expand` and `floating_window_close` on the buttons.
///
/// ```dart
/// Stack(
///   children: [
///     pages,
///     Positioned.fill(
///       child: QuarkFloatingWindow(
///         title: 'Harbor walk.mp4',
///         isPlaying: true,
///         onPlayPause: togglePlay,
///         onExpand: openFullPage,
///         onClose: stop,
///         child: picture,
///       ),
///     ),
///   ],
/// );
/// ```
class QuarkFloatingWindow extends StatefulWidget {
  /// Creates the window showing [child], named [title] to a screen reader.
  const QuarkFloatingWindow({
    required this.title,
    required this.isPlaying,
    required this.onPlayPause,
    required this.onExpand,
    required this.onClose,
    required this.child,
    this.error,
    super.key,
  });

  /// What the window shows, for a screen reader.
  final String title;

  /// Whether it is playing, which makes the play button pause.
  final bool isPlaying;

  /// Called to play or pause. Null leaves the button out.
  final VoidCallback? onPlayPause;

  /// Called to go back to the full page.
  final VoidCallback onExpand;

  /// Called to close the window.
  final VoidCallback onClose;

  /// Why nothing plays, shown in place of [child]; null for none.
  final String? error;

  /// The picture, given a 16:9 box to fill.
  final Widget child;

  @override
  State<QuarkFloatingWindow> createState() => _QuarkFloatingWindowState();
}

class _QuarkFloatingWindowState extends State<QuarkFloatingWindow> {
  static const _corners = [
    Alignment.topRight,
    Alignment.bottomRight,
    Alignment.bottomLeft,
    Alignment.topLeft,
  ];

  // An alignment rather than an offset, so the window stays inside the area as
  // that changes size.
  Alignment _at = _corners.first;

  /// Moves on from the corner nearest to the window.
  void _nextCorner() {
    double distance(Alignment corner) {
      final gap = corner - _at;
      return gap.x * gap.x + gap.y * gap.y;
    }

    final nearest = _corners.reduce(
      (a, b) => distance(b) < distance(a) ? b : a,
    );
    final next = (_corners.indexOf(nearest) + 1) % _corners.length;
    setState(() => _at = _corners[next]);
  }

  /// Moves the window by [delta], with [free] room to move in.
  void _drag(Offset delta, Size free) {
    double along(double from, double by, double room) =>
        room <= 0 ? from : (from + 2 * by / room).clamp(-1.0, 1.0);
    setState(
      () => _at = Alignment(
        along(_at.x, delta.dx, free.width),
        along(_at.y, delta.dy, free.height),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final media = MediaQuery.of(context);
    final gap = tokens.spacingSm;
    final error = widget.error;
    final insets = EdgeInsets.fromLTRB(
      media.padding.left + gap,
      media.padding.top + kToolbarHeight + gap,
      media.padding.right + gap,
      math.max(media.padding.bottom, media.viewInsets.bottom) + gap,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final area = insets.deflateSize(constraints.biggest);
        final width = constraints.maxWidth < 600 ? 240.0 : 320.0;
        final picture = Size(width, width * 9 / 16);
        final window = Size(width, picture.height + kMinInteractiveDimension);
        // What FittedBox shrinks the window to.
        final shown = applyBoxFit(BoxFit.scaleDown, window, area).destination;
        final free = Size(area.width - shown.width, area.height - shown.height);
        return Padding(
          padding: insets,
          child: Align(
            alignment: _at,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox.fromSize(
                size: window,
                child: Semantics(
                  container: true,
                  explicitChildNodes: true,
                  label: 'Small window, ${widget.title}',
                  child: Material(
                    key: const ValueKey('floating_window'),
                    color: tokens.card,
                    elevation: 8,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusLg),
                      side: BorderSide(color: tokens.border),
                    ),
                    child: Column(
                      children: [
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            key: const ValueKey('floating_window_picture'),
                            behavior: HitTestBehavior.opaque,
                            // The expand button says this to a screen reader.
                            excludeFromSemantics: true,
                            onTap: widget.onExpand,
                            onPanUpdate: (drag) => _drag(drag.delta, free),
                            child: SizedBox.fromSize(
                              size: picture,
                              child: error == null
                                  ? ExcludeSemantics(child: widget.child)
                                  : Center(
                                      child: Padding(
                                        padding: EdgeInsets.all(gap),
                                        child: Semantics(
                                          liveRegion: true,
                                          child: Text(
                                            error,
                                            maxLines: 4,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center,
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall
                                                ?.copyWith(color: tokens.error),
                                          ),
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            if (widget.onPlayPause case final onPlayPause?)
                              IconButton(
                                key: const ValueKey('floating_window_play'),
                                tooltip: widget.isPlaying ? 'Pause' : 'Play',
                                icon: Icon(
                                  widget.isPlaying
                                      ? QuarkIcons.pause
                                      : QuarkIcons.play_arrow,
                                ),
                                onPressed: onPlayPause,
                              ),
                            IconButton(
                              key: const ValueKey('floating_window_move'),
                              tooltip: 'Move to another corner',
                              icon: const Icon(QuarkIcons.open_with),
                              onPressed: _nextCorner,
                            ),
                            IconButton(
                              key: const ValueKey('floating_window_expand'),
                              tooltip: 'Expand',
                              icon: const Icon(QuarkIcons.open_in_full),
                              onPressed: widget.onExpand,
                            ),
                            IconButton(
                              key: const ValueKey('floating_window_close'),
                              tooltip: 'Close',
                              icon: const Icon(QuarkIcons.close),
                              onPressed: widget.onClose,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
