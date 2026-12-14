import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:quark_widgets/quark_widgets.dart';

/// Compact form of a parsed tree, for comparing: `tag(children)` for an
/// element, with `href` or name in brackets, and `"text"` for text.
String _shape(List<md.Node> nodes) => nodes
    .map((node) {
      if (node is! md.Element) return '"${node.textContent}"';
      final href = node.attributes[ChatMarkdown.hrefAttribute];
      final name = node.attributes[ChatMarkdown.nameAttribute];
      final extra = href ?? name;
      final inner = node.tag == 'pre' || node.tag == 'code'
          ? '"${node.textContent}"'
          : _shape(node.children ?? const []);
      return '${node.tag}${extra == null ? '' : '[$extra]'}($inner)';
    })
    .join(' ');

String _parse(String text, {List<String> names = const []}) =>
    _shape(ChatMarkdown.parse(text, mentionNames: names));

/// The rules chat reads Markdown by (#4408): a short allow-list of syntax,
/// everything else the text typed, and no link to anything but the web.
void main() {
  group('parse', () {
    test('reads emphasis, strikethrough and code', () {
      expect(
        _parse('**bold** *it* _also_ ~~gone~~ `x*y`'),
        'p(strong("bold") " " em("it") " " em("also") " " del("gone") " " '
        'code("x*y"))',
      );
    });

    test('reads fenced code, keeping its spacing', () {
      expect(_parse('```\n  a  b\n```'), 'pre("  a  b\n")');
    });

    test('reads quotes and both kinds of list', () {
      expect(_parse('> said'), 'blockquote(p("said"))');
      expect(_parse('- one\n- two'), 'ul(li("one") li("two"))');
      expect(_parse('1. one\n2. two'), 'ol(li("one") li("two"))');
    });

    test('keeps a line break a line break', () {
      expect(_parse('one\ntwo'), 'p("one" br() "two")');
    });

    test('a backslash escapes', () {
      expect(_parse(r'\*not italic\*'), 'p("*not italic*")');
    });

    test('leaves headings, tables, rules and HTML as typed', () {
      expect(_parse('# Title'), 'p("# Title")');
      expect(_parse('| a | b |\n|---|---|'), 'p("| a | b |" br() "|---|---|")');
      expect(_parse('<b>hi</b> &amp;'), 'p("<b>hi</b> &amp;")');
      expect(_parse('    indented'), 'p("    indented")');
    });

    test('never makes an image', () {
      const source = '![tracker](https://evil.example.com/pixel.png)';
      final tree = ChatMarkdown.parse(source);
      void noImage(md.Node node) {
        if (node is! md.Element) return;
        expect(node.tag, isNot('img'));
        node.children?.forEach(noImage);
      }

      tree.forEach(noImage);
      expect(ChatMarkdown.plainText(source), source);
    });

    test('makes a written web link a link', () {
      expect(
        _parse('[the **docs**](https://example.com/a)'),
        'p(chat-link[https://example.com/a]("the " strong("docs")))',
      );
      expect(
        _parse('[site](www.example.com)'),
        'p(chat-link[https://www.example.com]("site"))',
      );
    });

    test('leaves a link to anything but the web as typed', () {
      for (final href in [
        'javascript:alert(1)',
        'file:///etc/passwd',
        'data:text/html,hi',
        '/relative',
        'quark://x',
        'mailto:a@example.com',
      ]) {
        expect(
          ChatMarkdown.plainText('[go]($href)'),
          '[go]($href)',
          reason: href,
        );
        expect(_parse('[go]($href)'), isNot(contains('chat-link')));
      }
    });

    test('finds addresses and mentions in text, not in code or links', () {
      expect(
        _parse('**see https://a.example.com** @ann', names: ['ann']),
        'p(strong("see " chat-link[https://a.example.com]'
        '("https://a.example.com")) " " chat-mention[ann]("@ann"))',
      );
      expect(
        _parse('`https://a.example.com @ann`', names: ['ann']),
        'p(code("https://a.example.com @ann"))',
      );
      expect(
        _parse(
          '[@ann https://a.example.com](https://b.example.com)',
          names: ['ann'],
        ),
        'p(chat-link[https://b.example.com]("@ann https://a.example.com"))',
      );
    });

    test('without links, a written link is its label', () {
      expect(
        _shape(
          ChatMarkdown.parse(
            '[docs](https://example.com) https://example.com',
            findLinks: false,
          ),
        ),
        'p("docs" " https://example.com")',
      );
    });

    test('numbers links in order', () {
      final tree = ChatMarkdown.parse(
        'https://a.example.com [b](https://b.example.com) www.c.example.com',
      );
      final indexes = <String>[];
      void walk(md.Node node) {
        if (node is! md.Element) return;
        if (node.tag == ChatMarkdown.linkTag) {
          indexes.add(node.attributes[ChatMarkdown.linkIndexAttribute]!);
        }
        node.children?.forEach(walk);
      }

      tree.forEach(walk);
      expect(indexes, ['0', '1', '2']);
    });
  });

  group('plainText', () {
    test('drops the markup so search finds what a reader sees', () {
      expect(ChatMarkdown.plainText('**lunch** at _noon_'), 'lunch at noon');
      expect(ChatMarkdown.plainText('[menu](https://e.example.com)'), 'menu');
      expect(
        ChatMarkdown.plainText('> quoted\n\n- one\n- two\n\n```\ncode\n```'),
        'quoted\none\ntwo\ncode',
      );
    });
  });

  group('oneLine', () {
    test('strips markup and folds lines', () {
      expect(
        ChatMarkdown.oneLine('**lunch?**\n- tacos\n- soup'),
        'lunch? tacos soup',
      );
    });
  });
}
