import 'package:flutter/foundation.dart';
import 'package:quark/controllers/document_properties_mixin.dart';
import 'package:quark/models/qsheet_tab.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/previews_service.dart';
import 'package:quark/utils/document_properties_files.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Reads a workbook preview as `.qsheet` JSON bytes; [PreviewsService.sheet]
/// by default.
typedef LoadWorkbookPreviewFn =
    Future<Uint8List> Function(String path, {String? serial});

/// Converts a workbook into a sibling `.qsheet`;
/// [FilesService.convertXlsxToQsheet] by default.
typedef ConvertWorkbookFn =
    Future<String> Function(String path, {String? serial, bool overwrite});

/// State behind the read-only workbook viewer for the file at [path] (#3272):
/// the sheets the Quark parsed from the workbook, which tab is open, why it
/// could not be read, and whether "Open as Quark sheet" is running.
///
/// The Quark does the reading: [load] asks for the streamed `.qsheet` preview
/// and decodes its tabs through [QsheetTab.decodeAll], and [convert] asks for
/// the sibling `.qsheet`. Both calls are parameters, so a test passes fakes.
class WorkbookViewerController extends ChangeNotifier
    with SafeNotifier, DocumentPropertiesMixin {
  WorkbookViewerController({
    required this.path,
    this.serial,
    this.loadWorkbook = PreviewsService.sheet,
    this.convertWorkbook = FilesService.convertXlsxToQsheet,
    this.readProperties = PreviewsService.properties,
  });

  /// The file's files-relative path.
  @override
  final String path;

  /// The device the file is on, null for the internal drive.
  @override
  final String? serial;

  /// Fetches the `.qsheet` preview bytes for [path].
  final LoadWorkbookPreviewFn loadWorkbook;

  /// Converts [path] into a sibling `.qsheet` and returns its path.
  final ConvertWorkbookFn convertWorkbook;

  /// Fetches saved document properties for [path].
  @override
  final LoadDocumentPropertiesFn readProperties;

  List<QsheetTab> _tabs = const [];
  bool _hasLoaded = false;
  int _selectedIndex = 0;
  bool _isLoading = true;
  Object? _error;
  bool _isConverting = false;
  int _generation = 0;

  /// The workbook's sheets in tab order; empty until loaded.
  List<QsheetTab> get tabs => _tabs;

  /// The sheet names, in tab order.
  List<String> get tabNames => [for (final tab in _tabs) tab.name];

  /// The 0-based index of [currentTab].
  int get selectedIndex => _selectedIndex;

  /// The sheet currently shown, or null until loaded.
  QsheetTab? get currentTab => _tabs.isEmpty ? null : _tabs[_selectedIndex];

  /// Whether the workbook is still being loaded.
  bool get isLoading => _isLoading;

  /// What the load failed with, null once it succeeds. The page turns it into
  /// a plain-language sentence.
  Object? get error => _error;

  /// Whether "Open as Quark sheet" is currently running.
  bool get isConverting => _isConverting;

  /// Whether there is a workbook to convert: one that loaded and is not
  /// already converting.
  bool get canConvert => !_isLoading && _error == null && !_isConverting;

  @override
  DocumentProperties mergeProperties(DocumentProperties saved) =>
      _hasLoaded ? mergeParsedProperties(saved, sheets: _tabs.length) : saved;

  /// Loads (or reloads) the workbook, discarding stale responses from earlier
  /// calls.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      final bytes = await loadWorkbook(path, serial: serial);
      if (generation != _generation) return;
      final decoded = QsheetTab.decodeAll(bytes);
      _disposeTabs(_tabs);
      _tabs = decoded;
      _hasLoaded = true;
      _selectedIndex = 0;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Shows the sheet at [index], clamped to the workbook's tab range.
  void selectTab(int index) {
    if (_tabs.isEmpty) return;
    final target = index.clamp(0, _tabs.length - 1);
    if (target == _selectedIndex) return;
    _selectedIndex = target;
    notifyListeners();
  }

  /// Writes the workbook as a sibling `.qsheet` and returns its path. Throws
  /// what the request threw: an `ApiException` with status 409 when that
  /// `.qsheet` already exists and [overwrite] is off, for the page to ask
  /// about.
  Future<String> convert({bool overwrite = false}) async {
    _isConverting = true;
    notifyListeners();
    try {
      return await convertWorkbook(path, serial: serial, overwrite: overwrite);
    } finally {
      _isConverting = false;
      notifyListeners();
    }
  }

  static void _disposeTabs(List<QsheetTab> tabs) {
    for (final tab in tabs) {
      tab.dispose();
    }
  }

  @override
  void dispose() {
    _generation++;
    _disposeTabs(_tabs);
    _tabs = const [];
    super.dispose();
  }
}
