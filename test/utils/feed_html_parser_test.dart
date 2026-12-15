import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/feed_html_parser.dart';

void main() {
  test(
    'parses paragraphs, headings, entities, lists, tables, and safe links',
    () {
      const html = '''
      <h2>Hello &amp; Welcome &#8212; &#x1F600;</h2>
      <p>Read <a href="https://example.com/post?a=1" title="Post">this &ldquo;article&rdquo;</a>
      or <a href="mailto:hi@example.com">email</a>.</p>
      <ol start="3"><li>First</li><li>Second</li></ol>
      <table><thead><tr><th>Col</th></tr></thead><tbody><tr><td>Val</td></tr></tbody></table>
    ''';

      final nodes = parseSanitizedFeedHtml(html);
      final elements = nodes.whereType<FeedHtmlElement>().toList();
      expect(elements.map((e) => e.tag), ['h2', 'p', 'ol', 'table']);

      final h2Text = (elements[0].children.single as FeedHtmlText).text;
      expect(h2Text, 'Hello & Welcome \u2014 \u{1F600}');

      final links = elements[1].children.whereType<FeedHtmlElement>().toList();
      expect(links, hasLength(2));
      expect(links[0].attributes['href'], 'https://example.com/post?a=1');
      expect(links[0].attributes['title'], 'Post');
      expect(links[1].attributes['href'], 'mailto:hi@example.com');
    },
  );

  test(
    'drops active subtrees, strips raw img src, and blocks unsafe link schemes',
    () {
      const html = '''
      <script>alert('xss')</script>
      <style>body { display: none; }</style>
      <iframe src="https://evil.example"><p>hidden</p></iframe>
      <svg><circle r="5"/></svg>
      <p>
        <a href="javascript:alert(1)">bad</a>
        <a href="data:text/html,evil">data</a>
        <img src="https://tracker.example/pixel.png" alt="tracker">
        <img data-quark-image="abc123" src="https://leak.example/raw.png" srcset="https://leak.example/2x.png" alt="Safe" width="600" height="400">
        <img data-quark-image="../escape" alt="bad-key">
      </p>
    ''';

      final nodes = parseSanitizedFeedHtml(html);
      final elements = nodes.whereType<FeedHtmlElement>().toList();
      expect(elements.map((e) => e.tag), ['p']);

      final p = elements.single;
      final childElements = p.children.whereType<FeedHtmlElement>().toList();
      // Only the valid proxied img survives as an element; unsafe links unwrap to text.
      expect(childElements, hasLength(1));
      final img = childElements.single;
      expect(img.tag, 'img');
      expect(img.attributes, {
        'data-quark-image': 'abc123',
        'alt': 'Safe',
        'width': '600',
        'height': '400',
      });
      expect(img.attributes.containsKey('src'), isFalse);
      expect(img.attributes.containsKey('srcset'), isFalse);

      final text = p.children
          .whereType<FeedHtmlText>()
          .map((t) => t.text)
          .join();
      expect(text, contains('bad'));
      expect(text, contains('data'));
      expect(text, isNot(contains('alert')));
      expect(text, isNot(contains('hidden')));
      expect(text, isNot(contains('display: none')));
    },
  );

  test('safeFeedLinkUri validates http, https, and mailto strictly', () {
    expect(safeFeedLinkUri('https://example.com/a')?.host, 'example.com');
    expect(safeFeedLinkUri('http://example.com/a')?.scheme, 'http');
    expect(safeFeedLinkUri('mailto:a@example.com')?.scheme, 'mailto');
    expect(safeFeedLinkUri('javascript:alert(1)'), isNull);
    expect(safeFeedLinkUri('data:text/plain,hi'), isNull);
    expect(safeFeedLinkUri('#section'), isNull);
    expect(safeFeedLinkUri(''), isNull);
    expect(safeFeedLinkUri(null), isNull);
  });
}
