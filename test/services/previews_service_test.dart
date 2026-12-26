import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/previews_service.dart';
import 'package:quark/utils/document_viewer_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The document viewer's two requests (#3265): the block stream it draws,
/// and the conversion behind "Open as Quark doc".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final requests = <http.BaseRequest>[];

  void respondWith(
    http.StreamedResponse Function(http.BaseRequest request) respond,
  ) {
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient.streaming((request, _) async {
      requests.add(request);
      return respond(request);
    });
  }

  http.StreamedResponse text(String body, int status) =>
      http.StreamedResponse(Stream.value(utf8.encode(body)), status);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    requests.clear();
  });

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  const stream =
      '{"type":"meta","version":1,"format":"docx","title":"Café menu"}\n'
      '{"type":"heading","level":1,"runs":[{"text":"Experience"}]}\n'
      '{"type":"paragraph","align":"center","runs":[{"text":"Wrote ",'
      '"bold":true},{"text":"things","link":"https://example.com/"}]}\n'
      '{"type":"end","truncated":false,"words":3,"characters":18,'
      '"paragraphs":2,"warnings":["Headers and footers are left out."]}\n';

  group('document', () {
    test('asks the preview endpoint and parses the block stream', () async {
      // Split between the two bytes of the é, as a network read may.
      final bytes = utf8.encode(stream);
      final cut = bytes.indexOf(0xC3) + 1;
      respondWith(
        (_) => http.StreamedResponse(
          Stream.fromIterable([bytes.sublist(0, cut), bytes.sublist(cut)]),
          200,
        ),
      );

      final document = await PreviewsService.document(
        'papers/my cv.docx',
        serial: 'usb1',
      );

      final request = requests.single;
      expect(request.method, 'GET');
      expect(request.url.path, '$apiBasePath/previews/document');
      expect(request.url.queryParameters['filePath'], 'papers/my cv.docx');
      expect(request.url.queryParameters['serial'], 'usb1');
      expect(document.metadata?.title, 'Café menu');
      expect(document.blocks, hasLength(2));
      expect(document.blocks.first, isA<QuarkDocumentHeading>());
      final paragraph = document.blocks.last as QuarkDocumentParagraph;
      expect(paragraph.runs.last.link, 'https://example.com/');
      expect(document.summary?.words, 3);
      expect(document.summary?.warnings, ['Headers and footers are left out.']);
    });

    test('leaves the serial out for the internal drive', () async {
      respondWith((_) => text(stream, 200));

      await PreviewsService.document('cv.odt');

      expect(
        requests.single.url.queryParameters.containsKey('serial'),
        isFalse,
      );
    });

    test('a stream the Quark cut off is an error, not half a document', () {
      final cut = stream.substring(0, stream.indexOf('{"type":"end"'));
      respondWith((_) => text(cut, 200));

      expect(PreviewsService.document('cv.docx'), throwsFormatException);
    });

    test('a refusal carries its status', () async {
      respondWith((_) => text('{"error":"not a document"}', 400));

      await expectLater(
        PreviewsService.document('cv.docx'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400),
        ),
      );
    });

    test('a stream past the cap is refused, not held', () async {
      final megabyte = List<int>.filled(1024 * 1024, 0x20);
      respondWith(
        (_) => http.StreamedResponse(
          Stream.fromIterable(
            List.filled(
              DocumentViewerConfig.maxPreviewBytes ~/ megabyte.length + 1,
              megabyte,
            ),
          ),
          200,
        ),
      );

      await expectLater(
        PreviewsService.document('huge.docx'),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('previewPartUrl', () {
    test('names the part, the document and its drive', () {
      final url = previewPartUrl(
        'word/media/image 1.png',
        filePath: 'papers/my cv.docx',
        serial: 'usb1',
      );

      expect(url.path, '$apiBasePath/previews/part');
      expect(url.queryParameters['part'], 'word/media/image 1.png');
      expect(url.queryParameters['filePath'], 'papers/my cv.docx');
      expect(url.queryParameters['serial'], 'usb1');
      expect(url.queryParameters.containsKey('version'), isFalse);
    });

    test('reads the part out of a version when given one (#4738)', () {
      final url = previewPartUrl(
        'word/media/image1.png',
        filePath: 'papers/cv.docx',
        version: 'v1',
      );

      expect(url.queryParameters['version'], 'v1');
      expect(url.queryParameters.containsKey('serial'), isFalse);
    });
  });

  // #4738: the version history reads office documents through the previews.
  group('versions', () {
    test('a document version is asked for by its id', () async {
      respondWith((_) => text(stream, 200));

      await PreviewsService.document('papers/cv.docx', version: 'v1');

      expect(requests.single.url.queryParameters['version'], 'v1');
    });

    test('a presentation is read as slides, from a version', () async {
      respondWith(
        (_) => text(
          QslideCodec.encode(
            Presentation(
              title: 'Talk',
              slides: [
                Slide(id: 's1'),
                Slide(id: 's2'),
              ],
            ),
          ),
          200,
        ),
      );

      final deck = await PreviewsService.slides('talk.pptx', version: 'v1');

      final url = requests.single.url;
      expect(url.path, '$apiBasePath/previews/slides');
      expect(url.queryParameters['filePath'], 'talk.pptx');
      expect(url.queryParameters['version'], 'v1');
      expect(deck.slides, hasLength(2));
    });

    test('a workbook is read as a .qsheet, from a version (#4745)', () async {
      const body = '{"tabs":[{"name":"Ledger","data":{"rows":[["Item"]]}}]}';
      respondWith((_) => text(body, 200));

      final bytes = await PreviewsService.sheet('budget.xlsx', version: 'v1');

      final url = requests.single.url;
      expect(url.path, '$apiBasePath/previews/sheet');
      expect(url.queryParameters['filePath'], 'budget.xlsx');
      expect(url.queryParameters['version'], 'v1');
      expect(utf8.decode(bytes), body);
    });

    test('a workbook the Quark cut off is an error, not part of one', () {
      respondWith(
        (_) => text('{"tabs":[{"name":"Ledger","data":{"rows":[["It', 200),
      );

      expect(PreviewsService.sheet('budget.xlsx'), throwsFormatException);
    });

    test('a refused presentation carries its status', () async {
      respondWith((_) => text('{"error":"not found"}', 404));

      await expectLater(
        PreviewsService.slides('talk.pptx', version: 'v9'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
      );
    });
  });

  group('slidesPreview', () {
    final encoded = QslideCodec.encode(
      Presentation(
        title: 'Talk',
        slides: [
          Slide(id: 's1'),
          Slide(id: 's2'),
        ],
      ),
    );

    test('reads the presentation and X-Quark-Import-Warnings header', () async {
      respondWith(
        (_) => http.StreamedResponse(
          Stream.value(utf8.encode(encoded)),
          200,
          headers: const {'X-Quark-Import-Warnings': '3'},
        ),
      );

      final result = await PreviewsService.slidesPreview(
        'talks/deck.pptx',
        serial: 'usb1',
      );

      final url = requests.single.url;
      expect(url.path, '$apiBasePath/previews/slides');
      expect(url.queryParameters['filePath'], 'talks/deck.pptx');
      expect(url.queryParameters['serial'], 'usb1');
      expect(result.presentation.slides, hasLength(2));
      expect(result.warningCount, 3);
    });

    test('treats a missing or non-numeric warning header as zero', () async {
      for (final headers in [
        const <String, String>{},
        const {'X-Quark-Import-Warnings': 'not-a-number'},
        const {'X-Quark-Import-Warnings': '-2'},
      ]) {
        respondWith(
          (_) => http.StreamedResponse(
            Stream.value(utf8.encode(encoded)),
            200,
            headers: headers,
          ),
        );
        final result = await PreviewsService.slidesPreview('talk.pptm');
        expect(result.warningCount, 0);
      }
    });
  });

  group('properties', () {
    test('fetches and parses document properties with serial', () async {
      respondWith(
        (_) => text(
          '{"title":"Quarterly Report","author":"Ada Lovelace",'
          '"subject":"Finance","created":"2026-10-14T09:30:00Z",'
          '"modified":"2026-10-15T14:05:00Z","pages":12,"words":1234,'
          '"characters":7020,"slides":4,"sheets":3,'
          '"application":"LibreOffice Writer","countsSource":"saved"}',
          200,
        ),
      );

      final props = await PreviewsService.properties(
        'papers/q3 report.docx',
        serial: 'usb1',
      );

      final request = requests.single;
      expect(request.method, 'GET');
      expect(request.url.path, '$apiBasePath/previews/properties');
      expect(request.url.queryParameters['filePath'], 'papers/q3 report.docx');
      expect(request.url.queryParameters['serial'], 'usb1');
      expect(props.title, 'Quarterly Report');
      expect(props.author, 'Ada Lovelace');
      expect(props.subject, 'Finance');
      expect(props.created, DateTime.utc(2026, 10, 14, 9, 30));
      expect(props.modified, DateTime.utc(2026, 10, 15, 14, 5));
      expect(props.pages, 12);
      expect(props.words, 1234);
      expect(props.characters, 7020);
      expect(props.slides, 4);
      expect(props.sheets, 3);
      expect(props.application, 'LibreOffice Writer');
      expect(props.countsSource, 'saved');
    });

    test('leaves serial out for the internal drive', () async {
      respondWith((_) => text('{"countsSource":"saved"}', 200));

      final props = await PreviewsService.properties('talks/deck.odp');

      expect(
        requests.single.url.queryParameters.containsKey('serial'),
        isFalse,
      );
      expect(props.isEmpty, isTrue);
      expect(props.countsSource, 'saved');
    });

    test('rejects non-object JSON and propagates API refusals', () async {
      respondWith((_) => text('[]', 200));
      await expectLater(
        PreviewsService.properties('bad.docx'),
        throwsFormatException,
      );

      respondWith((_) => text('{"error":"malformed"}', 400));
      await expectLater(
        PreviewsService.properties('bad.docx'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400),
        ),
      );
    });
  });

  group('convertDocumentToQdoc', () {
    test('posts the document and reads where the copy landed', () async {
      respondWith(
        (_) => text(
          '{"path":"papers/cv.qdoc","truncated":true,"words":120,'
          '"warnings":["Images are left out."]}',
          200,
        ),
      );

      final result = await FilesService.convertDocumentToQdoc(
        'papers/cv.docx',
        serial: 'usb1',
        overwrite: true,
      );

      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '$apiBasePath/files/convert/document');
      expect(request.url.queryParameters, {
        'filePath': 'papers/cv.docx',
        'serial': 'usb1',
        'overwrite': 'true',
      });
      expect(result.path, 'papers/cv.qdoc');
      expect(result.truncated, isTrue);
      expect(result.warnings, ['Images are left out.']);
    });

    test('does not ask to overwrite unless told to', () async {
      respondWith((_) => text('{"path":"cv.qdoc","warnings":[]}', 200));

      final result = await FilesService.convertDocumentToQdoc('cv.docx');

      expect(requests.single.url.queryParameters, {'filePath': 'cv.docx'});
      expect(result.truncated, isFalse);
      expect(result.warnings, isEmpty);
    });

    test('an existing .qdoc is a 409 for the caller to ask about', () async {
      respondWith((_) => text('{"error":"exists"}', 409));

      await expectLater(
        FilesService.convertDocumentToQdoc('cv.docx'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 409),
        ),
      );
    });

    test('an answer with no path is an error', () async {
      respondWith((_) => text('{"warnings":[]}', 200));

      await expectLater(
        FilesService.convertDocumentToQdoc('cv.docx'),
        throwsA(isA<Exception>()),
      );
    });
  });
}
