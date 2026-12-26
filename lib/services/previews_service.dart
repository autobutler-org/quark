import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/document_viewer_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_slides/quark_slides.dart' show Presentation, QslideCodec;
import 'package:quark_widgets/quark_widgets.dart';

/// The URL one picture inside an office package is fetched from,
/// `GET /api/v1/previews/part`.
///
/// [part] is the zip entry (`word/media/image1.png`, `ppt/media/image3.png`,
/// `Pictures/image1.png`).
/// [filePath] is the package on the device [serial] (null for the Quark's own
/// storage); [version], a version id from its history, reads the picture out
/// of that version instead of the file as it is now. The bearer token is
/// added when the app holds one, so an image widget, which cannot send an
/// Authorization header, can still authenticate.
///
/// api: GET /api/v1/previews/part
Uri previewPartUrl(
  String part, {
  required String filePath,
  String? serial,
  String? version,
}) {
  final token = AppSettings.instance.bearerToken;
  return _previewUri('$apiBasePath/previews/part', filePath, serial, version, {
    'part': part,
    if (token != null && token.isNotEmpty) 'token': token,
  });
}

Uri _previewUri(
  String endpoint,
  String filePath,
  String? serial,
  String? version, [
  Map<String, String> extra = const {},
]) {
  final serialValue = serial?.trim() ?? '';
  final query = {
    'filePath': filePath,
    ...extra,
    if (serialValue.isNotEmpty) 'serial': serialValue,
    if (version != null && version.isNotEmpty) 'version': version,
  };
  return apiBaseUri
      .resolve(endpoint)
      .replace(
        query: query.entries
            .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
            .join('&'),
      );
}

/// A presentation the Quark converted for read-only viewing (#3268): the
/// decoded [presentation] and [warningCount], the number of features left out
/// or simplified as reported in `X-Quark-Import-Warnings`.
typedef SlidesPreview = ({Presentation presentation, int warningCount});

/// Reads the converted forms the Quark serves for files it parses itself
/// (docs/architecture/read-only-documents.md): the app draws what comes
/// back and never opens the office file.
class PreviewsService {
  PreviewsService._();

  /// The response header counting what a slides preview left out or
  /// simplified.
  static const importWarningsHeader = 'x-quark-import-warnings';

  /// Reads the `.docx`, `.docm`, `.odt` or `.rtf` document at [path] as the
  /// block stream the document viewer draws. With a [version] id it reads that
  /// version from the file's history (#4738) rather than the file as it is.
  ///
  /// The stream is read whole, up to [DocumentViewerConfig.maxPreviewBytes],
  /// and parsed off the UI isolate. One the Quark cut off partway has no end
  /// line and throws a [FormatException], so half a document is never shown
  /// as a whole one. A refused request throws an [ApiException], a
  /// [DriveNotConnected] when the file's drive is unplugged.
  ///
  /// api: GET /api/v1/previews/document
  static Future<QuarkDocument> document(
    String path, {
    String? serial,
    String? version,
  }) async => compute(
    _parseDocument,
    (await _read(
      '$apiBasePath/previews/document',
      path,
      serial,
      version,
    )).bytes,
  );

  /// Reads the `.pptx`, `.pptm`, `.ppsx` or `.odp` presentation at [path] as
  /// the presentation the slide viewer draws, along with the warning count from
  /// `X-Quark-Import-Warnings` (#3268, #3274). With a [version] id it reads
  /// that version from the file's history (#4738).
  ///
  /// Read and refused as [document] is.
  ///
  /// api: GET /api/v1/previews/slides
  static Future<SlidesPreview> slidesPreview(
    String path, {
    String? serial,
    String? version,
  }) async {
    final response = await _read(
      '$apiBasePath/previews/slides',
      path,
      serial,
      version,
    );
    final presentation = await compute(_parseSlides, response.bytes);
    final raw = response.headers[importWarningsHeader];
    final parsed = raw == null ? 0 : (int.tryParse(raw.trim()) ?? 0);
    return (presentation: presentation, warningCount: parsed < 0 ? 0 : parsed);
  }

  /// Reads the `.pptx`, `.pptm`, `.ppsx` or `.odp` presentation at [path] as
  /// the presentation the slide viewer draws: what "Open as Quark slides" would
  /// write, stored nowhere. A picture is named `part:<entry>`, fetched with
  /// [previewPartUrl]. With a [version] id it reads that version from the
  /// file's history (#4738).
  ///
  /// Read and refused as [document] is.
  ///
  /// api: GET /api/v1/previews/slides
  static Future<Presentation> slides(
    String path, {
    String? serial,
    String? version,
  }) async => (await slidesPreview(
    path,
    serial: serial,
    version: version,
  )).presentation;

  /// Reads the workbook (`.xlsx`, `.xlsm`, `.ods`, `.xls`) at [path] as the
  /// `.qsheet` JSON the sheet grid draws: what "Open as Quark sheet" would write,
  /// stored nowhere (#4745). With a [version] id it reads that version from
  /// the file's history.
  ///
  /// Read and refused as [document] is. The Quark stops a workbook past its
  /// import limits partway, and what that leaves is not whole JSON, so it
  /// throws a [FormatException] rather than showing part of a workbook as
  /// the whole of it.
  ///
  /// api: GET /api/v1/previews/sheet
  static Future<Uint8List> sheet(
    String path, {
    String? serial,
    String? version,
  }) async => compute(
    _checkSheet,
    (await _read('$apiBasePath/previews/sheet', path, serial, version)).bytes,
  );

  /// Reads what the office document at [path] says about itself (title, author,
  /// subject, dates, application, and last saved counts) from its metadata
  /// entry (#3275).
  ///
  /// Only the small metadata part is read (OOXML `docProps`, ODF `meta.xml`,
  /// RTF `\info`), never the body. A refused request throws an [ApiException],
  /// or [DriveNotConnected] when the file's drive is unplugged.
  ///
  /// api: GET /api/v1/previews/properties
  static Future<DocumentProperties> properties(
    String path, {
    String? serial,
  }) async {
    final response = await _read(
      '$apiBasePath/previews/properties',
      path,
      serial,
      null,
    );
    final root = jsonDecode(utf8.decode(response.bytes, allowMalformed: true));
    if (root is! Map<String, dynamic>) {
      throw const FormatException('Not a document properties object');
    }
    return DocumentProperties.fromJson(root);
  }

  /// The body and lowercased headers [endpoint] answers for [path], whole, up
  /// to [DocumentViewerConfig.maxPreviewBytes].
  ///
  /// api: none
  static Future<({Uint8List bytes, Map<String, String> headers})> _read(
    String endpoint,
    String path,
    String? serial,
    String? version,
  ) async {
    final request = http.Request(
      'GET',
      _previewUri(endpoint, path, serial, version),
    );
    final response = await FilesService.instance.authenticatedSend(request);
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      // A refusal's body is the Quark's short JSON error, never the document.
      final body = await response.stream.bytesToString();
      throwFileApiError(status, body, 'Failed to preview the document');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      bytes.add(chunk);
      if (bytes.length > DocumentViewerConfig.maxPreviewBytes) {
        throw Exception('Document preview is larger than the viewer reads');
      }
    }
    final headers = {
      for (final entry in response.headers.entries)
        entry.key.toLowerCase(): entry.value,
    };
    return (bytes: bytes.takeBytes(), headers: headers);
  }
}

QuarkDocument _parseDocument(Uint8List bytes) =>
    QuarkDocument.parse(utf8.decode(bytes, allowMalformed: true));

Presentation _parseSlides(Uint8List bytes) =>
    QslideCodec.decode(utf8.decode(bytes, allowMalformed: true));

/// [bytes] when they are a whole `.qsheet` envelope; a [FormatException]
/// otherwise.
Uint8List _checkSheet(Uint8List bytes) {
  final root = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  if (root is! Map<String, dynamic> || root['tabs'] is! List) {
    throw const FormatException('Not a .qsheet');
  }
  return bytes;
}
