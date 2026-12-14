import 'package:material_ui/material_ui.dart';

import 'quark_app_bar.dart';

/// The body of an editor whose document is a fixed-shape page, such as a
/// slide, laid out for the window it is in.
///
/// At [QuarkAppBar.compactBreakpoint] and wider it shows [wide] and nothing
/// else. Narrower — a phone — it stacks, top to bottom:
///
/// - the optional [header], such as an upload's progress;
/// - the stage, as wide as the window and as tall as [aspectRatio] makes a
///   page [stageInset] in from each side, so the page fills the width
///   instead of floating in an empty box;
/// - the optional [strip], such as page thumbnails, right under the page;
/// - whatever height is left, empty;
/// - the optional [toolbar], along the bottom.
///
/// On a short screen, such as a phone with its keyboard up, the stage gives
/// up height before the strip or the toolbar do.
///
/// [stageBuilder] builds the stage and is handed the padding to leave around
/// the page: the stage draws into the whole box, so a selection handle on
/// the page's edge still has room.
///
/// Key prefixes: `editor_layout_stage` on the phone's stage box.
///
/// ```dart
/// QuarkEditorLayout(
///   aspectRatio: 16 / 9,
///   wide: Row(children: [sidePanel, Expanded(child: canvas)]),
///   stageBuilder: (context, padding) => SlideCanvas(padding: padding, ...),
///   strip: thumbnails,
///   toolbar: QuarkBottomToolbar(items: [...]),
/// );
/// ```
class QuarkEditorLayout extends StatelessWidget {
  /// Lays out [wide] on a wide window, and the stage from [stageBuilder]
  /// over [strip] and [toolbar] on a phone.
  const QuarkEditorLayout({
    required this.wide,
    required this.stageBuilder,
    required this.aspectRatio,
    this.header,
    this.strip,
    this.toolbar,
    super.key,
  });

  /// The whole body at [QuarkAppBar.compactBreakpoint] and wider.
  final Widget wide;

  /// Builds the phone's stage, which leaves [EdgeInsets] around the page.
  final Widget Function(BuildContext context, EdgeInsets padding) stageBuilder;

  /// The page's width over its height, such as 16 / 9.
  final double aspectRatio;

  /// What sits above the stage on a phone; null for nothing.
  final Widget? header;

  /// What sits right under the stage on a phone; null for nothing.
  final Widget? strip;

  /// What sits along the bottom on a phone; null for nothing.
  final Widget? toolbar;

  /// The space between the page and each edge of the window on a phone.
  static const double stageInset = 8;

  /// Whether the window is narrow enough for the phone layout.
  static bool isCompact(BuildContext context) => QuarkAppBar.isCompact(context);

  @override
  Widget build(BuildContext context) {
    if (!isCompact(context)) return wide;
    final header = this.header;
    final strip = this.strip;
    final toolbar = this.toolbar;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?header,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final pageWidth = constraints.maxWidth - 2 * stageInset;
                    final height = pageWidth / aspectRatio + 2 * stageInset;
                    return SizedBox(
                      key: const ValueKey('editor_layout_stage'),
                      height: height.clamp(0, constraints.maxHeight),
                      child: stageBuilder(
                        context,
                        const EdgeInsets.all(stageInset),
                      ),
                    );
                  },
                ),
              ),
              ?strip,
            ],
          ),
        ),
        ?toolbar,
      ],
    );
  }
}
