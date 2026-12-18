import 'package:quark/utils/file_kind.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// File extensions whose embedded metadata `GET /api/v0/previews/properties`
/// reads (matching the server's `formatForName` table, #3275).
const documentPropertiesExtensions = {
  '.docx',
  '.docm',
  '.dotx',
  '.dotm',
  '.pptx',
  '.pptm',
  '.ppsx',
  '.potx',
  '.xlsx',
  '.xlsm',
  '.xltx',
  '.xltm',
  '.odt',
  '.ott',
  '.odp',
  '.otp',
  '.ods',
  '.ots',
  '.rtf',
};

/// Whether the Quark can read embedded document properties for [name].
bool supportsDocumentProperties(String name) =>
    documentPropertiesExtensions.contains(fileExtension(name));

/// Returns [saved] with any parsed counts from the open viewer taking
/// precedence and `countsSource` marked `'parsed'` (#3275).
DocumentProperties mergeParsedProperties(
  DocumentProperties saved, {
  String? title,
  int? pages,
  int? words,
  int? characters,
  int? slides,
  int? sheets,
}) => DocumentProperties(
  title: saved.title ?? title,
  author: saved.author,
  subject: saved.subject,
  created: saved.created,
  modified: saved.modified,
  pages: pages ?? saved.pages,
  words: words ?? saved.words,
  characters: characters ?? saved.characters,
  slides: slides ?? saved.slides,
  sheets: sheets ?? saved.sheets,
  application: saved.application,
  countsSource: 'parsed',
);
