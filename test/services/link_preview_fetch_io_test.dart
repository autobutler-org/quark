import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/link_preview_fetch_io.dart';
import 'package:quark/utils/chat_config.dart';

/// Real sockets, whatever the test binding installed.
class _RealHttp extends HttpOverrides {}

/// The sender's device making a link preview (#4637), against a page served
/// on loopback: it reads the head and the picture, and a slow, huge or
/// broken page is no preview and no error.
void main() {
  late HttpServer server;
  late Uri base;
  late Future<void> Function(HttpRequest request) handle;
  final served = <String>[];

  setUp(() async {
    served.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      served.add(request.uri.path);
      try {
        await handle(request);
      } on Object {
        // The client went away first.
      }
    });
  });
  tearDown(() => server.close(force: true));

  Future<void> html(HttpRequest request, String body) async {
    request.response.headers.contentType = ContentType.html;
    request.response.write(body);
    await request.response.close();
  }

  Future<T> real<T>(Future<T> Function() body) =>
      HttpOverrides.runWithHttpOverrides(body, _RealHttp());

  test('reads the title, tags and picture, through a redirect', () async {
    final picture = Uint8List.fromList(List.filled(300, 9));
    handle = (request) async {
      switch (request.uri.path) {
        case '/short':
          await request.response.redirect(base.resolve('/articles/1'));
        case '/articles/1':
          await html(
            request,
            '<html><head><title>T</title>'
            '<meta property="og:title" content="A story">'
            '<meta property="og:site_name" content="Example">'
            '<meta property="og:image" content="../img/cover.png">'
            '</head><body>${'x' * 1000}</body></html>',
          );
        case '/img/cover.png':
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(picture);
          await request.response.close();
      }
    };
    Uint8List? downscaled;
    final preview = await real(
      () => fetchLinkPreviewIo(
        base.resolve('/short'),
        downscale: (bytes) async => downscaled = bytes,
      ),
    );

    // The preview is for the address in the message, not where it went.
    expect(preview?.url, base.resolve('/short').toString());
    expect(preview?.title, 'A story');
    expect(preview?.siteName, 'Example');
    expect(downscaled, picture);
    expect(preview?.image, picture);
    expect(served, ['/short', '/articles/1', '/img/cover.png']);
  });

  test('a picture too large after downscaling is left out, the card '
      'kept', () async {
    handle = (request) async {
      if (request.uri.path == '/page') {
        await html(
          request,
          '<head><meta property="og:title" content="T">'
          '<meta property="og:image" content="/big.png"></head>',
        );
        return;
      }
      request.response.headers.contentType = ContentType('image', 'png');
      request.response.add(List.filled(10, 1));
      await request.response.close();
    };
    final preview = await real(
      () => fetchLinkPreviewIo(
        base.resolve('/page'),
        downscale: (bytes) async =>
            Uint8List(ChatConfig.linkPreviewImageMaxBytes + 1),
      ),
    );
    expect(preview?.title, 'T');
    expect(preview?.image, isNull);
  });

  test('a huge page is read only up to its cap', () async {
    var streaming = true;
    addTearDown(() => streaming = false);
    handle = (request) async {
      request.response.headers.contentType = ContentType.html;
      // A head that never ends, and a page that never does either.
      request.response.write(
        '<html><head><meta property="og:title" content="Big">',
      );
      while (streaming) {
        request.response.add(utf8.encode('<!-- ${'z' * 8000} -->'));
        await request.response.flush();
      }
    };
    // Only a reader that stops at the cap finishes before the timeout.
    final preview = await real(
      () => fetchLinkPreviewIo(
        base.resolve('/'),
        timeout: const Duration(seconds: 10),
        downscale: (b) async => b,
      ),
    );
    expect(preview?.title, 'Big');
  });

  test('a slow page gives up quietly', () async {
    handle = (request) async {
      await Future<void>.delayed(const Duration(seconds: 5));
      await html(request, '<title>Too late</title>');
    };
    final watch = Stopwatch()..start();
    final preview = await real(
      () => fetchLinkPreviewIo(
        base.resolve('/'),
        timeout: const Duration(milliseconds: 300),
      ),
    );
    expect(preview, isNull);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('a broken page, or one that is not HTML, is no preview', () async {
    handle = (request) async {
      switch (request.uri.path) {
        case '/error':
          request.response.statusCode = 500;
          await html(request, '<title>Oops</title>');
        case '/json':
          request.response.headers.contentType = ContentType.json;
          request.response.write('{"title": "not html"}');
          await request.response.close();
        case '/empty':
          await html(request, '<html><head></head></html>');
      }
    };
    for (final path in ['/error', '/json', '/empty']) {
      expect(
        await real(() => fetchLinkPreviewIo(base.resolve(path))),
        isNull,
        reason: path,
      );
    }
    // Nothing listens on port 1.
    expect(
      await real(() => fetchLinkPreviewIo(Uri.parse('http://127.0.0.1:1/'))),
      isNull,
    );
    expect(await fetchLinkPreviewIo(Uri.parse('ftp://example.com/')), isNull);
  });
}
