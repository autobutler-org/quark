import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Interactive preview of [QuarkComicView] across layout modes and reading
/// directions, logging page turns and preload requests to the gallery event
/// panel.
class ComicViewDemo extends StatefulWidget {
  /// Creates the demo, logging events through [log].
  const ComicViewDemo({required this.log, super.key});

  /// Writes one line to the gallery's event panel.
  final void Function(String event) log;

  @override
  State<ComicViewDemo> createState() => _ComicViewDemoState();
}

class _ComicViewDemoState extends State<ComicViewDemo> {
  final _controller = QuarkComicViewController();
  var _layout = ComicLayoutMode.singlePage;
  var _rtl = false;
  var _page = 0;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final mode in ComicLayoutMode.values)
              ChoiceChip(
                mouseCursor: WidgetStateMouseCursor.clickable,
                label: Text(mode.label),
                selected: _layout == mode,
                onSelected: (_) => setState(() => _layout = mode),
              ),
            FilterChip(
              mouseCursor: WidgetStateMouseCursor.clickable,
              label: const Text('Right to left'),
              selected: _rtl,
              onSelected: (v) => setState(() => _rtl = v),
            ),
            Text(
              'Page ${_page + 1} of 5',
              style: TextStyle(color: tokens.secondaryForeground),
            ),
          ],
        ),
        SizedBox(
          height: 300,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: tokens.border),
              borderRadius: BorderRadius.circular(tokens.radiusMd),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              child: QuarkComicView(
                pageCount: 5,
                layoutMode: _layout,
                rightToLeft: _rtl,
                controller: _controller,
                maxImageBytes: 1024 * 1024,
                pageSizeBytes: (p) => p == 4 ? 2 * 1024 * 1024 : 100 * 1024,
                onPageChanged: (page) {
                  setState(() => _page = page);
                  widget.log('QuarkComicView.onPageChanged($page)');
                },
                onPreloadPage: (page) =>
                    widget.log('QuarkComicView.onPreloadPage($page)'),
                onCenterTap: () => widget.log('QuarkComicView.onCenterTap'),
                pageBuilder: (context, page) => Container(
                  height: _layout == ComicLayoutMode.fitWidth ? 560 : 280,
                  margin: EdgeInsets.all(tokens.spacingSm),
                  decoration: BoxDecoration(
                    color: tokens.card,
                    border: Border.all(color: tokens.border),
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    page == 0 ? 'Cover (Page 1)' : 'Page ${page + 1}',
                    style: TextStyle(
                      color: tokens.foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
