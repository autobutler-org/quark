import 'package:quark/utils/file_kind.dart';

/// The extensions the read-only workbook viewer opens: Excel workbooks, with
/// or without macros. OpenDocument (`.ods`) and legacy binary (`.xls`) join
/// here once backend preview and conversion support (#3271) lands.
const workbookViewerExtensions = {'.xlsx', '.xlsm'};

/// Whether the file called [name] opens in the read-only workbook viewer
/// (#3272).
bool opensInWorkbookViewer(String name) =>
    workbookViewerExtensions.contains(fileExtension(name));

/// The path of the `.qsheet` that "Open as Quark sheet" writes beside the
/// workbook at [path]: the same folder and name, with the extension swapped.
String siblingQsheetPath(String path) {
  final slash = path.lastIndexOf('/');
  final dot = path.lastIndexOf('.');
  return '${dot > slash + 1 ? path.substring(0, dot) : path}.qsheet';
}
