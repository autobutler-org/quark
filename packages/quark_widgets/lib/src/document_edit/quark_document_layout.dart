import 'package:material_ui/material_ui.dart';

import '../layout/quark_app_bar.dart';

/// Lays out a document editor: the page the document is written on, and the
/// bars around it, in one shape for a desktop and another for a phone.
///
/// Wide, the page is a bordered card at most [maxPageWidth] across, with the
/// [toolbar] and [findBar] above it and the [statusBar] under it.
///
/// Below [QuarkAppBar.compactBreakpoint], on a phone, the card is dropped: a
/// card's margins and padding took a third of the width and left the text
/// small (#4228). The [page] runs edge to edge with [compactSidePadding] on
/// either side, [toolbar] and [statusBar] are left out (the editor offers
/// what they held elsewhere), and the [formatBar] sits pinned to the bottom,
/// which is just above the on-screen keyboard. [bodyFontSizeOf] tells the
/// editor which body size goes with the layout it is in.
///
/// Key prefixes: `document_layout_page` on the page's surface.
///
/// ```dart
/// QuarkDocumentLayout(
///   pageColor: pageScheme.surface,
///   pageBorderColor: pageScheme.outline,
///   toolbar: editing ? fullToolbar : null,
///   formatBar: editing ? QuarkFormatBar(...) : null,
///   statusBar: statusBar,
///   page: editor,
/// );
/// ```
class QuarkDocumentLayout extends StatelessWidget {
  /// Creates a document editor's layout around [page].
  const QuarkDocumentLayout({
    required this.page,
    required this.pageColor,
    required this.pageBorderColor,
    this.toolbar,
    this.findBar,
    this.statusBar,
    this.formatBar,
    super.key,
  });

  /// The body text size on a phone: large enough to read without zooming.
  static const double compactBodyFontSize = 17;

  /// The body text size on the wide page card.
  static const double wideBodyFontSize = 14;

  /// The space either side of the text on a phone, where there is no card.
  static const double compactSidePadding = 20;

  /// The widest the page card grows on a wide screen.
  static const double maxPageWidth = 900;

  /// Below this height for the wide page area — such as a short landscape
  /// screen with the find bar and software keyboard open — the card's outer
  /// top gap, deep vertical padding, and status strip give way so the page
  /// keeps usable typing height (#6046).
  static const double shortHeightBreakpoint = 220;

  /// Whether a layout in [context] is the phone one.
  static bool isCompact(BuildContext context) => QuarkAppBar.isCompact(context);

  /// The body text size for the layout in [context]: [compactBodyFontSize]
  /// on a phone, [wideBodyFontSize] otherwise. Headings scale from it.
  static double bodyFontSizeOf(BuildContext context) =>
      isCompact(context) ? compactBodyFontSize : wideBodyFontSize;

  /// The editor itself.
  final Widget page;

  /// The page's paper color, which may differ from the app's theme.
  final Color pageColor;

  /// The page card's border on a wide screen.
  final Color pageBorderColor;

  /// The full formatting toolbar above the page, wide only. Null hides it.
  final Widget? toolbar;

  /// The find bar above the page, in either layout. Null hides it.
  final Widget? findBar;

  /// The strip under the page card, wide only. Null hides it.
  final Widget? statusBar;

  /// The short formatting bar pinned under the page on a phone, where the
  /// keyboard comes up. Phone only. Null hides it.
  final Widget? formatBar;

  @override
  Widget build(BuildContext context) {
    final compact = isCompact(context);
    final toolbar = this.toolbar;
    final findBar = this.findBar;
    final statusBar = this.statusBar;
    final formatBar = this.formatBar;
    Widget buildSurface({required bool shortWide}) => DecoratedBox(
      key: const ValueKey('document_layout_page'),
      decoration: compact
          ? BoxDecoration(color: pageColor)
          : BoxDecoration(
              color: pageColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: pageBorderColor),
            ),
      child: Padding(
        padding: compact
            ? const EdgeInsets.fromLTRB(
                compactSidePadding,
                16,
                compactSidePadding,
                0,
              )
            : EdgeInsets.symmetric(
                horizontal: 40,
                vertical: shortWide ? 8 : 24,
              ),
        child: page,
      ),
    );

    return Column(
      children: [
        if (!compact && toolbar != null) toolbar,
        ?findBar,
        Expanded(
          child: compact
              ? buildSurface(shortWide: false)
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final shortWide =
                        constraints.maxHeight < shortHeightBreakpoint;
                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: maxPageWidth,
                        ),
                        child: Column(
                          children: [
                            Expanded(
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  24,
                                  shortWide ? 4 : 16,
                                  24,
                                  0,
                                ),
                                child: buildSurface(shortWide: shortWide),
                              ),
                            ),
                            if (!shortWide) ?statusBar,
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        if (compact && formatBar != null) formatBar,
      ],
    );
  }
}
