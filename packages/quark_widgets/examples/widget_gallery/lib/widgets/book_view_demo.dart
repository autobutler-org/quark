// cspell:ignore OEBPS

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import 'book_style_knob.dart';

/// A three-chapter book in `QuarkBookView`, with knobs for the reader's style.
///
/// Chapters load only when the view asks for them and are released when it
/// moves on, the way the reader page will hold them, and every callback goes
/// to the event panel through [log].
class BookViewDemo extends StatefulWidget {
  /// Creates the demo, logging through [log].
  const BookViewDemo({required this.log, super.key});

  /// Writes one line to the gallery's event panel.
  final void Function(String event) log;

  @override
  State<BookViewDemo> createState() => _BookViewDemoState();
}

class _BookViewDemoState extends State<BookViewDemo> {
  final _controller = QuarkBookViewController();
  var _style = BookReaderStyle.standard;
  var _mode = BookReadingMode.paged;
  var _showControls = true;
  var _sepia = false;
  var _first = 0;
  var _last = 0;

  static const _sepiaPage = Color(0xFFF4ECD8);
  static const _sepiaInk = Color(0xFF3B2F2A);

  @override
  Widget build(BuildContext context) {
    final style = _sepia
        ? _style.copyWith(pageColor: _sepiaPage, textColor: _sepiaInk)
        : _style;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            BookStyleKnob(
              label: 'Size ${_style.fontSize.round()}',
              value: _style.fontSize,
              min: 12,
              max: 36,
              onChanged: (v) =>
                  setState(() => _style = _style.copyWith(fontSize: v)),
            ),
            BookStyleKnob(
              label: 'Line height ${_style.lineHeight.toStringAsFixed(1)}',
              value: _style.lineHeight,
              min: 1,
              max: 2.4,
              onChanged: (v) =>
                  setState(() => _style = _style.copyWith(lineHeight: v)),
            ),
            BookStyleKnob(
              label: 'Margins ${_style.sideMargin.round()}',
              value: _style.sideMargin,
              min: 0,
              max: 96,
              onChanged: (v) =>
                  setState(() => _style = _style.copyWith(sideMargin: v)),
            ),
            BookStyleKnob(
              label: 'Paragraph gap ${_style.paragraphSpacing.round()}',
              value: _style.paragraphSpacing,
              min: 0,
              max: 40,
              onChanged: (v) =>
                  setState(() => _style = _style.copyWith(paragraphSpacing: v)),
            ),
            BookStyleKnob(
              label: 'Indent ${_style.paragraphIndent.toStringAsFixed(1)}',
              value: _style.paragraphIndent,
              min: 0,
              max: 3,
              onChanged: (v) =>
                  setState(() => _style = _style.copyWith(paragraphIndent: v)),
            ),
            FilterChip(
              mouseCursor: WidgetStateMouseCursor.clickable,
              label: const Text('Paged'),
              selected: _mode == BookReadingMode.paged,
              onSelected: (on) => setState(
                () => _mode = on
                    ? BookReadingMode.paged
                    : BookReadingMode.scrolling,
              ),
            ),
            FilterChip(
              mouseCursor: WidgetStateMouseCursor.clickable,
              label: const Text('Page buttons'),
              selected: _showControls,
              onSelected: (on) => setState(() => _showControls = on),
            ),
            FilterChip(
              mouseCursor: WidgetStateMouseCursor.clickable,
              label: const Text('Justify'),
              selected: _style.textAlign == BookTextAlign.justify,
              onSelected: (on) => setState(
                () => _style = _style.copyWith(
                  textAlign: on ? BookTextAlign.justify : BookTextAlign.left,
                ),
              ),
            ),
            FilterChip(
              mouseCursor: WidgetStateMouseCursor.clickable,
              label: const Text('Sepia'),
              selected: _sepia,
              onSelected: (on) => setState(() => _sepia = on),
            ),
            OutlinedButton(
              onPressed: () =>
                  _controller.jumpTo(const BookLocator(chapter: 2, block: 4)),
              child: const Text('Jump to chapter 3'),
            ),
          ],
        ),
        SizedBox(
          height: 560,
          child: QuarkBookView(
            chapterCount: _demoBook.length,
            mode: _mode,
            showPageControls: _showControls,
            chapterBuilder: (chapter) => chapter < _first || chapter > _last
                ? const BookChapterLoading()
                : BookChapterLoaded(_demoBook[chapter]),
            style: style,
            controller: _controller,
            onChaptersNeeded: (first, last) {
              widget.log('QuarkBookView.onChaptersNeeded($first, $last)');
              setState(() {
                _first = first;
                _last = last;
              });
            },
            onLocatorChanged: (locator) =>
                widget.log('QuarkBookView.onLocatorChanged($locator)'),
            onReachedEnd: () => widget.log('QuarkBookView.onReachedEnd'),
            onLinkTap: (href) => widget.log('QuarkBookView.onLinkTap($href)'),
            onLocatorTap: (target) =>
                widget.log('QuarkBookView.onLocatorTap($target)'),
            onNoteTap: (target) =>
                widget.log('QuarkBookView.onNoteTap($target)'),
            onImageTap: (image) =>
                widget.log('QuarkBookView.onImageTap(${image.part})'),
            onRetryChapter: (chapter) =>
                widget.log('QuarkBookView.onRetryChapter($chapter)'),
            imageBuilder: (context, image) => DecoratedBox(
              decoration: BoxDecoration(
                color: QuarkTokens.of(context).card,
                borderRadius: BorderRadius.circular(
                  QuarkTokens.of(context).radiusMd,
                ),
              ),
              child: const Center(
                child: Icon(QuarkIcons.image_outlined, size: 64),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The three fake chapters, written for the gallery.
final List<List<QuarkDocumentBlock>> _demoBook = [
  for (final source in [_chapterOne, _chapterTwo, _chapterThree])
    QuarkDocument.parse(source).blocks,
];

const _meta = '{"type":"meta","version":1,"format":"epub"}';
const _end =
    '{"type":"end","truncated":false,"words":0,"characters":0,'
    '"paragraphs":0,"warnings":[]}';

String _paragraphs(String chapter, int count) => [
  for (var n = 1; n <= count; n++)
    '{"type":"paragraph","characters":190,"runs":[{"text":"$chapter, '
        'paragraph $n. The lighthouse keeper wrote the weather in the log '
        'each evening, then climbed the stairs to trim the wick. Gulls '
        'argued on the rail below, and the tide came in as it always did."}]}',
].join('\n');

final _chapterOne =
    '''
$_meta
{"type":"heading","level":1,"characters":17,"runs":[{"text":"The "},{"text":"Lighthouse","smallCaps":true}]}
{"type":"paragraph","characters":120,"runs":[{"text":"Every story about the island begins with the lamp"},{"text":"1","locator":{"spine":0,"anchor":"n1"},"noteRef":true},{"text":". See "},{"text":"the harbor","locator":{"spine":1,"anchor":"harbor"}},{"text":", or read "},{"text":"the almanac","link":"https://example.com/almanac"},{"text":"."}]}
${_paragraphs('Chapter one', 8)}
{"type":"paragraph","quote":1,"characters":60,"runs":[{"text":"Keep the light, and the light will keep you.","italic":true}]}
{"type":"sceneBreak"}
${_paragraphs('Chapter one, later', 6)}
{"type":"paragraph","note":"n1","anchors":["n1"],"characters":45,"runs":[{"text":"1. The lamp was first lit in the spring."}]}
$_end
''';

final _chapterTwo =
    '''
$_meta
{"type":"heading","level":1,"anchors":["harbor"],"characters":11,"runs":[{"text":"The Harbor"}]}
${_paragraphs('Chapter two', 6)}
{"type":"image","part":"OEBPS/images/harbor.png","alt":"The harbor at dawn","width":600,"height":400}
{"type":"listItem","ordered":true,"level":0,"marker":"1.","characters":10,"runs":[{"text":"Nets mended"}]}
{"type":"listItem","ordered":true,"level":0,"marker":"2.","characters":10,"runs":[{"text":"Boats painted"}]}
${_paragraphs('Chapter two, later', 8)}
$_end
''';

final _chapterThree =
    '''
$_meta
{"type":"heading","level":1,"characters":9,"runs":[{"text":"The Storm"}]}
${_paragraphs('Chapter three', 14)}
{"type":"paragraph","align":"center","characters":7,"runs":[{"text":"The End"}]}
$_end
''';
