import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/widgets/feeds/feed_article_content.dart';
import 'package:quark/widgets/feeds/feed_proxied_image.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final samplePng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
  );

  setUp(FeedProxiedImage.clearMemoryCache);
  tearDown(FeedProxiedImage.clearMemoryCache);

  Widget wrap(Widget child) => MaterialApp(
    theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  List<TextSpan> collectTextSpans(WidgetTester tester) {
    final spans = <TextSpan>[];
    for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
      rich.text.visitChildren((span) {
        if (span is TextSpan) spans.add(span);
        return true;
      });
    }
    return spans;
  }

  testWidgets(
    'renders rich sanitized HTML and never loads raw third-party img src',
    (tester) async {
      final fetchedImages = <(int, String)>[];
      final openedUris = <Uri>[];

      const html = '''
<h1>Release Notes</h1>
<h2>Highlights</h2>
<p>Intro <strong>bold</strong>, <em>italic</em>, <code>inlineCode()</code>, <del>old</del>, and <mark>new</mark>.</p>
<blockquote><p>Quoted wisdom</p></blockquote>
<pre><code>final answer = 42;</code></pre>
<ul><li>First bullet</li><li>Second bullet</li></ul>
<ol><li>Step one</li><li>Step two</li></ol>
<table>
  <caption>Benchmarks</caption>
  <thead><tr><th>Engine</th><th>Score</th></tr></thead>
  <tbody><tr><td>A</td><td>10</td><td>Extra cell</td></tr></tbody>
</table>
<details><summary>Show internals</summary><p>Hidden detail text</p></details>
<figure>
  <img src="https://evil.example/tracker.png" alt="Blocked raw tracker">
  <img data-quark-image="img-hero" src="https://evil.example/ignored.png" alt="Hero image">
  <figcaption>Caption line</figcaption>
</figure>
<script>alert('xss')</script>
<iframe src="https://evil.example/frame"></iframe>
<svg><script>alert(2)</script></svg>
<p>Visit <a href="https://example.org/docs">safe docs</a>, email <a href="mailto:hi@example.org">support</a>, or <a href="javascript:alert(1)">bad link</a>.</p>
''';

      await tester.pumpWidget(
        wrap(
          FeedArticleContent(
            entryId: 42,
            html: html,
            fallbackSummary: '',
            imagePolicy: FeedImagePolicy.proxy,
            fetchImage: (entryId, key) async {
              fetchedImages.add((entryId, key));
              return samplePng;
            },
            onOpenLink: (uri) async => openedUris.add(uri),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Release Notes', findRichText: true), findsOneWidget);
      expect(find.text('Highlights', findRichText: true), findsOneWidget);
      expect(find.text('Quoted wisdom', findRichText: true), findsOneWidget);
      expect(
        find.text('final answer = 42;', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('First bullet', findRichText: true), findsOneWidget);
      expect(find.text('Step two', findRichText: true), findsOneWidget);
      expect(find.text('Benchmarks', findRichText: true), findsOneWidget);
      expect(find.text('Extra cell', findRichText: true), findsOneWidget);
      expect(find.text('Caption line', findRichText: true), findsOneWidget);
      expect(find.textContaining('alert('), findsNothing);

      // Zero Image.network widgets and raw src without data-quark-image is dropped completely.
      for (final image in tester.widgetList<Image>(find.byType(Image))) {
        expect(image.image, isA<MemoryImage>());
      }
      expect(find.textContaining('Blocked raw tracker'), findsNothing);
      expect(fetchedImages, [(42, 'img-hero')]);
      expect(
        find.byKey(const ValueKey('feed_image_42_img-hero_rendered')),
        findsOneWidget,
      );

      // Details disclosure starts collapsed and opens on tap.
      expect(find.text('Hidden detail text', findRichText: true), findsNothing);
      await tester.tap(find.text('Show internals'));
      await tester.pumpAndSettle();
      expect(
        find.text('Hidden detail text', findRichText: true),
        findsOneWidget,
      );

      // Link allowlist: https + mailto get recognizers; javascript: is stripped/inert.
      final spans = collectTextSpans(tester);
      final safeSpan = spans.firstWhere((s) => s.text == 'safe docs');
      final mailtoSpan = spans.firstWhere((s) => s.text == 'support');
      final badInteractive = spans.where(
        (s) => (s.text ?? '').contains('bad link') && s.recognizer != null,
      );

      expect(safeSpan.recognizer, isA<TapGestureRecognizer>());
      expect(mailtoSpan.recognizer, isA<TapGestureRecognizer>());
      expect(badInteractive, isEmpty);

      (safeSpan.recognizer! as TapGestureRecognizer).onTap!();
      (mailtoSpan.recognizer! as TapGestureRecognizer).onTap!();
      expect(openedUris, [
        Uri.parse('https://example.org/docs'),
        Uri.parse('mailto:hi@example.org'),
      ]);
    },
  );

  testWidgets(
    'block policy skips remote image fetch until user taps Load via Quark proxy',
    (tester) async {
      final fetchedImages = <(int, String)>[];

      await tester.pumpWidget(
        wrap(
          FeedArticleContent(
            entryId: 99,
            html: '<p><img data-quark-image="img-1" alt="Diagram"></p>',
            fallbackSummary: '',
            imagePolicy: FeedImagePolicy.block,
            fetchImage: (entryId, key) async {
              fetchedImages.add((entryId, key));
              return Uint8List.fromList(samplePng);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(fetchedImages, isEmpty);
      expect(find.text('Remote images blocked for this feed'), findsOneWidget);
      expect(find.text('Diagram'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('feed_image_99_img-1_blocked')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('feed_image_99_img-1_load_proxy')),
      );
      await tester.pumpAndSettle();

      expect(fetchedImages, [(99, 'img-1')]);
      expect(
        find.byKey(const ValueKey('feed_image_99_img-1_rendered')),
        findsOneWidget,
      );
    },
  );
}
