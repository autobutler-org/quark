import 'package:flutter/foundation.dart';
import 'package:quark/controllers/document_properties_mixin.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/controllers/slide_present_controller.dart';
import 'package:quark/controllers/slides_controller.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/previews_service.dart';
import 'package:quark/services/slides_service.dart';
import 'package:quark/utils/document_properties_files.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Reads a presentation (`.pptx`, `.pptm`, `.ppsx`, or `.odp`) as the viewer's
/// decoded deck and warning count; [PreviewsService.slidesPreview] by default.
typedef LoadPresentationPreviewFn =
    Future<SlidesPreview> Function(String path, {String? serial});

/// State behind the read-only presentation viewer for the file at [path]
/// (#3268, #3274): the converted [presentation], the active slide [index],
/// speaker notes visibility, the dismissible import warning notice, and whether
/// "Open as Quark slides" is running.
///
/// The Quark does the conversion: [load] asks `GET /api/v1/previews/slides`
/// and holds the decoded deck and warning count, and [importAsSlides] asks
/// `POST /api/v1/files/import/pptx` or `POST /api/v1/files/import/odp`
/// according to [path]'s extension. Both calls and the URL builders are
/// parameters, so tests pass fakes.
class PresentationViewerController extends ChangeNotifier
    with SafeNotifier, DocumentPropertiesMixin {
  /// Creates a controller for the presentation at [path] on [serial] (null for
  /// the internal drive), opening at [startIndex] (0-based).
  PresentationViewerController({
    required this.path,
    this.serial,
    this.startIndex = 0,
    this.loadSlides = PreviewsService.slidesPreview,
    this.importPowerPoint = SlidesService.importPresentation,
    this.partUrl = previewPartUrl,
    this.mediaUrl = FilesService.constructMediaUrl,
    this.readProperties = PreviewsService.properties,
  });

  /// The file's files-relative path.
  @override
  final String path;

  /// The device the file is on, null for the internal drive.
  @override
  final String? serial;

  /// The slide to open at, counting from 0; clamped once the deck loads.
  final int startIndex;

  /// Fetches the read-only preview deck and its warning count.
  final LoadPresentationPreviewFn loadSlides;

  /// Imports the presentation into a sibling `.qslide`.
  final ImportPowerPointFn importPowerPoint;

  /// Builds the URL a picture inside [path] is fetched from.
  final PartUrlFn partUrl;

  /// Builds the download URL for a file-backed picture reference.
  final MediaUrlFn mediaUrl;

  /// Fetches saved document properties for [path].
  @override
  final LoadDocumentPropertiesFn readProperties;

  Presentation? _presentation;
  int _warningCount = 0;
  bool _warningsDismissed = false;
  int _index = 0;
  bool _notesOpen = false;
  bool _isLoading = true;
  Object? _error;
  bool _isImporting = false;
  int _generation = 0;

  /// The presentation, once loaded.
  Presentation? get presentation => _presentation;

  /// The slides in show order; empty until loaded.
  List<Slide> get slides => _presentation?.slides ?? const [];

  /// The 0-based index of [currentSlide].
  int get index => _index;

  /// The slide currently shown, or null until loaded or when the deck is empty.
  Slide? get currentSlide => slides.isEmpty ? null : slides[_index];

  /// Plain-text speaker notes for [currentSlide].
  String get speakerNotes => currentSlide?.notes ?? '';

  /// Whether [currentSlide] is the first slide.
  bool get isFirst => _index == 0;

  /// Whether [currentSlide] is the last slide.
  bool get isLast => slides.isEmpty || _index >= slides.length - 1;

  /// How many items the server left out or simplified when converting the deck.
  int get warningCount => _warningCount;

  /// Whether the reader dismissed the warnings banner.
  bool get warningsDismissed => _warningsDismissed;

  /// Whether the speaker notes panel is open.
  bool get notesOpen => _notesOpen;

  /// Whether the presentation is still being loaded.
  bool get isLoading => _isLoading;

  /// What the load failed with, null once it succeeds.
  Object? get error => _error;

  /// Whether "Open as Quark slides" is currently running.
  bool get isImporting => _isImporting;

  /// Whether Present can start: a loaded presentation with at least one slide.
  bool get canPresent => !_isLoading && _error == null && slides.isNotEmpty;

  /// Whether "Open as Quark slides" can run: loaded and not already importing.
  bool get canImport => !_isLoading && _error == null && !_isImporting;

  @override
  DocumentProperties mergeProperties(DocumentProperties saved) {
    final deck = _presentation;
    if (deck == null) return saved;
    return mergeParsedProperties(saved, slides: deck.slides.length);
  }

  /// Resolves a slide picture's [source] to the URL it is fetched from: a
  /// [PackagePartImage] through [partUrl] against [path], and any file-backed
  /// image through [mediaUrl].
  Uri imageUrl(String source) {
    final trimmed = source.trim();
    switch (ImageSource.parse(trimmed)) {
      case PackagePartImage(:final part):
        return partUrl(part, filePath: path, serial: serial);
      case QuarkFileImage() || UploadedAssetImage():
        return mediaUrl(trimmed.replaceAll(RegExp(r'^/+'), ''), serial: serial);
    }
  }

  /// Loads (or reloads) the presentation, discarding stale responses from
  /// earlier calls.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      final result = await loadSlides(path, serial: serial);
      if (generation != _generation) return;
      _presentation = result.presentation;
      _warningCount = result.warningCount;
      _warningsDismissed = false;
      final count = result.presentation.slides.length;
      _index = count == 0 ? 0 : startIndex.clamp(0, count - 1);
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Shows the slide at [index], clamped to the deck's range.
  void goTo(int index) {
    if (slides.isEmpty) return;
    final target = index.clamp(0, slides.length - 1);
    if (target == _index) return;
    _index = target;
    notifyListeners();
  }

  /// Shows the next slide; no-op on the last slide.
  void next() => goTo(_index + 1);

  /// Shows the previous slide; no-op on the first slide.
  void previous() => goTo(_index - 1);

  /// Shows or hides the speaker notes panel.
  void toggleNotes() {
    _notesOpen = !_notesOpen;
    notifyListeners();
  }

  /// Dismisses the warnings banner for this session.
  void dismissWarnings() {
    if (_warningsDismissed) return;
    _warningsDismissed = true;
    notifyListeners();
  }

  /// Imports the presentation as a `.qslide` beside the original and returns
  /// where it landed along with any warnings.
  Future<PowerPointImport> importAsSlides() async {
    _isImporting = true;
    notifyListeners();
    try {
      return await importPowerPoint(path, serial: serial);
    } finally {
      _isImporting = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }
}
