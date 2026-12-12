import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/link_preview_html.dart';

/// What a link preview reads from a page (#4637): the title and the Open
/// Graph tags in its head, and nothing hidden in a script, a style or a
/// comment.
void main() {
  test('reads og tags, preferring og:title to the title', () {
    final tags = readLinkPreviewTags('''
<!doctype html><html><head>
<title>Fallback</title>
<meta property="og:title" content="The &quot;real&quot; title &amp; more">
<meta property='og:site_name' content='Example News'>
<meta content="Short and sweet." property="og:description" />
<meta property="og:image" content="/img/cover.jpg">
</head><body><meta property="og:title" content="from the body"></body></html>
''');
    expect(tags.title, 'The "real" title & more');
    expect(tags.siteName, 'Example News');
    expect(tags.description, 'Short and sweet.');
    expect(tags.image, '/img/cover.jpg');
  });

  test('falls back to the title element, decoding references', () {
    final tags = readLinkPreviewTags(
      '<HTML><HEAD><TITLE>Caf&#233; &#x2014; menu</TITLE></HEAD>',
    );
    expect(tags.title, 'Café — menu');
    expect(tags.siteName, isNull);
    expect(tags.image, isNull);
  });

  test('ignores tags inside scripts, styles, comments and an unclosed '
      'script cut off by the byte limit', () {
    final tags = readLinkPreviewTags('''
<head>
<script>document.write('<meta property="og:title" content="from a script">')</script>
<!-- <meta property="og:site_name" content="from a comment"> -->
<style>/* <title>from a style</title> */</style>
<meta property="og:description" content="real">
<script src="x.js"><meta property="og:image" content="cut-off.jpg">
''');
    expect(tags.title, isNull);
    expect(tags.siteName, isNull);
    expect(tags.description, 'real');
    expect(tags.image, isNull);
  });

  test('a page with nothing to say says nothing', () {
    final tags = readLinkPreviewTags('just some text, no html at all');
    expect(tags.title, isNull);
    expect(tags.siteName, isNull);
    expect(tags.description, isNull);
    expect(tags.image, isNull);
  });
}
