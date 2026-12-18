import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Orientation;
import 'package:quark/controllers/book_reader_controller.dart'
    show LoadDeviceNameFn, LoadReadingStateFn, SaveReadingStateFn;
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/reading_device_name.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show PdfPageFit, PdfViewMode;

/// Reads how PDFs are laid out in an orientation;
/// [AppSettings.pdfViewSettings] by default.
typedef LoadPdfViewSettingsFn =
    PdfViewSettings Function(Orientation orientation);

/// Keeps how PDFs are laid out in an orientation;
/// [AppSettings.setPdfViewSettings] by default.
typedef SavePdfViewSettingsFn =
    Future<void> Function(Orientation orientation, PdfViewSettings settings);

/// State behind the PDF reader for the PDF at [path] (#4902): where it
/// opens, where the reader is now, and the notice that says it opened where
/// they left off on another device.
///
/// [load] reads the reader's saved place, kept on the Quark through the
/// reading API (#4847), so every device opens the PDF on the same page.
/// [startLocator] is that place, or null for the first page. When another
/// device saved it, [resumeNotice] says which, until [dismissNotice] or the
/// reader turns the page.
///
/// [showPlace] records the place as the reader scrolls and saves it once
/// they have rested on it for [saveDelay]; [dispose] saves a place still
/// waiting. The progress saved is the page over the page count, which the
/// library shows. Every service call is a parameter, so a test passes
/// fakes.
///
/// [viewSettings] are how the pages are laid out (#4903), kept on this
/// device apart for each [orientation], which the page keeps current. The
/// "View" panel opens with [toggleSettings]; changing the view keeps the
/// reader's [page].
class PdfReaderController extends ChangeNotifier with SafeNotifier {
  /// Creates the state for the PDF at [path] on the drive [serial], null
  /// for the internal drive.
  PdfReaderController({
    required this.path,
    this.serial,
    this.loadReadingState = ReadingStateService.get,
    this.saveReadingState = ReadingStateService.save,
    this.loadDeviceName = readingDeviceName,
    this.saveDelay = BookReaderConfig.saveDelay,
    this.loadViewSettings = _storedViewSettings,
    this.saveViewSettings = _storeViewSettings,
  });

  static PdfViewSettings _storedViewSettings(Orientation orientation) =>
      AppSettings.instance.pdfViewSettings(orientation);

  static Future<void> _storeViewSettings(
    Orientation orientation,
    PdfViewSettings settings,
  ) => AppSettings.instance.setPdfViewSettings(orientation, settings);

  /// The PDF's files-relative path.
  final String path;

  /// The drive the PDF is on; null for the internal drive.
  final String? serial;

  final LoadReadingStateFn loadReadingState;
  final SaveReadingStateFn saveReadingState;
  final LoadDeviceNameFn loadDeviceName;

  /// How long the reader rests on a place before it is saved.
  final Duration saveDelay;

  final LoadPdfViewSettingsFn loadViewSettings;
  final SavePdfViewSettingsFn saveViewSettings;

  Orientation _orientation = Orientation.portrait;
  late PdfViewSettings _view = loadViewSettings(_orientation);
  bool _settingsOpen = false;

  /// The screen's orientation, which picks the [viewSettings] in use. The
  /// page keeps it current.
  Orientation get orientation => _orientation;
  set orientation(Orientation value) {
    if (value == _orientation) return;
    _orientation = value;
    _view = loadViewSettings(value);
    notifyListeners();
  }

  /// How the pages are laid out in the current [orientation].
  PdfViewSettings get viewSettings => _view;

  /// Whether the "View" panel is open.
  bool get settingsOpen => _settingsOpen;

  /// Opens the "View" panel, or closes it when it is open.
  void toggleSettings() {
    _settingsOpen = !_settingsOpen;
    notifyListeners();
  }

  /// Closes the "View" panel.
  void closeSettings() {
    if (!_settingsOpen) return;
    _settingsOpen = false;
    notifyListeners();
  }

  /// Lays the pages out as [mode].
  void setViewMode(PdfViewMode mode) => _setView(_view.copyWith(mode: mode));

  /// Sizes each page by [fit].
  void setPageFit(PdfPageFit fit) => _setView(_view.copyWith(fit: fit));

  /// Whether the first page stands alone in two-page mode.
  void setCoverAlone(bool alone) => _setView(_view.copyWith(coverAlone: alone));

  /// Puts the view back to its defaults, a column scrolled at the page's
  /// width.
  void resetView() => _setView(const PdfViewSettings());

  void _setView(PdfViewSettings view) {
    if (view == _view) return;
    _view = view;
    notifyListeners();
    unawaited(
      saveViewSettings(_orientation, view).catchError((Object e) {
        debugPrint('PdfReaderController: could not keep the view: $e');
      }),
    );
  }

  bool _isLoading = true;
  PdfLocator? _start;
  PdfLocator? _here;
  int _pageCount = 0;
  String? _resumeNotice;
  int _generation = 0;

  Timer? _saveTimer;
  PdfLocator? _pending;
  PdfLocator? _saved;

  /// Whether the saved place is still being read.
  bool get isLoading => _isLoading;

  /// Where the PDF opens: the saved place, or null for the first page.
  PdfLocator? get startLocator => _start;

  /// The page showing, counted from 1; 0 before the PDF has opened.
  int get page => _here?.page ?? 0;

  /// How many pages the PDF has; 0 before it has opened.
  int get pageCount => _pageCount;

  /// "Picked up where you left off on …" while the PDF opened at a place
  /// another device saved; null otherwise.
  String? get resumeNotice => _resumeNotice;

  /// Where the scrubber's thumb sits, 0 to 1: the start of the page showing,
  /// so it lines up with that page's mark.
  double get scrubberPosition =>
      _pageCount == 0 ? 0 : ((page - 1) / _pageCount).clamp(0.0, 1.0);

  List<double> _pageStarts = const [];
  List<String> _pageNames = const [];

  /// Where each page starts along the scrubber, 0 to 1, one per page.
  List<double> get pageStarts {
    if (_pageStarts.length != _pageCount) {
      _pageStarts = [for (var i = 0; i < _pageCount; i++) i / _pageCount];
    }
    return _pageStarts;
  }

  /// Each page's name on the scrubber, "Page 1" on, one per page.
  List<String> get pageNames {
    if (_pageNames.length != _pageCount) {
      _pageNames = [for (var i = 1; i <= _pageCount; i++) 'Page $i'];
    }
    return _pageNames;
  }

  /// The page, counted from 1, at [fraction] (0 to 1) along the scrubber.
  int pageAt(double fraction) => _pageCount == 0
      ? 1
      : (fraction * _pageCount).floor().clamp(0, _pageCount - 1) + 1;

  /// How far through the PDF [place] is, as the library shows it: the page
  /// over the page count, so the last page reads as all of it.
  double progressAt(PdfLocator place) =>
      _pageCount == 0 ? 0 : (place.page / _pageCount).clamp(0.0, 1.0);

  /// Reads the reader's saved place and this device's name together. A
  /// place that cannot be read opens the PDF at its first page.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    _resumeNotice = null;
    notifyListeners();
    final state = loadReadingState(
      path,
      serial: serial,
    ).then<ReadingState?>((state) => state, onError: (Object _) => null);
    final here = loadDeviceName().then(
      trimReadingDeviceName,
      onError: (Object _) => '',
    );
    final saved = await state;
    final deviceName = await here;
    if (generation != _generation || isDisposed) return;
    _start = saved?.pdfLocator;
    _saved = _start;
    final savedOn = saved?.deviceName.trim() ?? '';
    // Only a place another device saved needs saying; a device that cannot
    // name itself cannot tell, so it says nothing.
    if (_start != null &&
        savedOn.isNotEmpty &&
        deviceName.isNotEmpty &&
        savedOn != deviceName) {
      _resumeNotice = 'Picked up where you left off on $savedOn';
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Hides [resumeNotice].
  void dismissNotice() {
    if (_resumeNotice == null) return;
    _resumeNotice = null;
    notifyListeners();
  }

  /// Records [place] in a PDF of [pageCount] pages as where the reader is,
  /// and saves it once they rest there for [saveDelay].
  void showPlace(PdfLocator place, int pageCount) {
    final turned = place.page != page || pageCount != _pageCount;
    // Turning away from the page it opened on answers the notice.
    if (_here != null && place.page != _here!.page) _resumeNotice = null;
    _here = place;
    _pageCount = pageCount;
    if (turned) notifyListeners();
    _saveTimer?.cancel();
    _pending = place == _saved ? null : place;
    if (_pending != null) {
      _saveTimer = Timer(saveDelay, () => unawaited(flush()));
    }
  }

  /// Saves a place still waiting for [saveDelay] now. A save that fails is
  /// dropped; the next move saves again.
  Future<void> flush() async {
    _saveTimer?.cancel();
    final place = _pending;
    _pending = null;
    if (place == null) return;
    try {
      await saveReadingState(
        path,
        serial: serial,
        locator: place.encode(),
        progress: progressAt(place),
      );
      _saved = place;
    } catch (e) {
      debugPrint('PdfReaderController: could not save the place: $e');
    }
  }

  @override
  void dispose() {
    // Closing the PDF saves where it was left.
    unawaited(flush());
    _generation++;
    super.dispose();
  }
}
