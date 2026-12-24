import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/services/raw_develop_service.dart';
import 'package:quark/utils/photo_edit_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Function signature for loading a RAW photo's saved recipe and decoder state.
typedef LoadRawDevelopStateFn =
    Future<RawDevelopState> Function(String relPath, {String? serial});

/// Function signature for persisting a RAW photo's non-destructive recipe.
typedef SaveRawDevelopRecipeFn =
    Future<RawDevelopRecipe> Function(
      String relPath,
      RawDevelopRecipe recipe, {
      String? serial,
    });

/// Function signature for requesting a developed JPEG preview of a RAW photo.
typedef PreviewRawDevelopFn =
    Future<Uint8List> Function(
      String relPath,
      RawDevelopRecipe recipe, {
      String? serial,
      int maxSide,
    });

/// Function signature for computing deterministic Auto RAW settings.
typedef AutoRawDevelopFn =
    Future<RawDevelopAutoResult> Function(String relPath, {String? serial});

/// Function signature for exporting a full-size JPEG copy from a RAW photo.
typedef ExportRawDevelopCopyFn =
    Future<RawDevelopExportResult> Function(
      String relPath,
      RawDevelopRecipe recipe, {
      String? serial,
      String? destDir,
    });

/// State and orchestration behind the camera RAW development editor (#4208):
/// loads any saved non-destructive recipe, debounces and coalesces preview
/// requests (keeping at most one in flight), manages undo/redo history and
/// Show original, toggles one-tap Auto, saves the recipe beside the RAW file,
/// and exports a full-size JPEG copy without ever modifying the original RAW.
class RawDevelopController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for the RAW photo at [relPath].
  RawDevelopController({
    required this.relPath,
    this.serial,
    this.loadState = RawDevelopService.getState,
    this.saveRecipeCall = RawDevelopService.saveRecipe,
    this.loadPreview = RawDevelopService.preview,
    this.autoDevelop = RawDevelopService.auto,
    this.exportCopyCall = RawDevelopService.exportCopy,
    this.debounce = PhotoEditConfig.previewDebounce,
  });

  /// The RAW photo's relative path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal drive.
  final String? serial;

  /// Injectable state loader (defaults to [RawDevelopService.getState]).
  final LoadRawDevelopStateFn loadState;

  /// Injectable recipe saver (defaults to [RawDevelopService.saveRecipe]).
  final SaveRawDevelopRecipeFn saveRecipeCall;

  /// Injectable preview fetcher (defaults to [RawDevelopService.preview]).
  final PreviewRawDevelopFn loadPreview;

  /// Injectable Auto analyzer (defaults to [RawDevelopService.auto]).
  final AutoRawDevelopFn autoDevelop;

  /// Injectable full-size JPEG exporter (defaults to [RawDevelopService.exportCopy]).
  final ExportRawDevelopCopyFn exportCopyCall;

  /// How long slider movement rests before a preview is requested.
  final Duration debounce;

  RawDevelopRecipe _recipe = const RawDevelopRecipe();
  RawDevelopRecipe _savedRecipe = const RawDevelopRecipe();
  String _decoder = 'preview';
  final List<_RawStep> _steps = [const _RawStep(RawDevelopRecipe(), null)];
  int _stepIndex = 0;
  bool _stepOpen = false;

  Uint8List? _preview;
  RawDevelopRecipe? _previewOf;
  Object? _previewError;
  bool _isPreviewing = false;

  Uint8List? _original;
  bool _showingOriginal = false;
  bool _loadingOriginal = false;

  RawDevelopRecipe? _auto;
  RawDevelopRecipe? _autoApplied;
  RawDevelopRecipe? _beforeAuto;
  bool _autoLoading = false;

  bool _isSaving = false;
  Timer? _timer;

  /// Current development recipe.
  RawDevelopRecipe get recipe => _recipe;

  /// Recipe last loaded from or saved to the Quark.
  RawDevelopRecipe get savedRecipe => _savedRecipe;

  /// Active backend decoder (`dcraw_emu`, `dcraw`, or `preview`).
  String get decoder => _decoder;

  /// Latest developed preview JPEG bytes, or null until the first arrives.
  Uint8List? get preview => _preview;

  /// Preview currently shown: neutral original while [showingOriginal], else
  /// the developed [preview].
  Uint8List? get shownPreview =>
      _showingOriginal ? (_original ?? _preview) : _preview;

  /// Whether the editor is currently comparing against the undeveloped look.
  bool get showingOriginal => _showingOriginal;

  /// Latest preview/load error, or null.
  Object? get previewError => _previewError;

  /// Whether a preview request is in flight.
  bool get isPreviewing => _isPreviewing;

  /// Whether a recipe save or full-size JPEG export is running.
  bool get isSaving => _isSaving;

  /// Whether the sliders differ from the recipe stored on the Quark.
  bool get hasUnsavedChanges => _recipe != _savedRecipe;

  /// Whether either the recipe differs from saved or is non-identity (so
  /// saving a recipe or exporting a copy is meaningful).
  bool get canFinish =>
      _preview != null && (hasUnsavedChanges || !_recipe.isIdentity);

  /// Whether there is an earlier step to undo to.
  bool get canUndo => _stepIndex > 0;

  /// Whether there is an undone step to redo.
  bool get canRedo => _stepIndex < _steps.length - 1;

  /// Whether Auto's computed values are currently what the sliders hold.
  bool get isAutoOn => _autoApplied != null && _autoApplied == _recipe;

  /// Whether Auto analysis is currently running.
  bool get isAutoLoading => _autoLoading;

  /// Loads any stored recipe and draws the initial preview.
  Future<void> load() async {
    try {
      final state = await loadState(relPath, serial: serial);
      if (isDisposed) return;
      _decoder = state.decoder;
      _savedRecipe = state.recipe;
      _recipe = state.recipe;
      _steps
        ..clear()
        ..add(_RawStep(_recipe, null));
      _stepIndex = 0;
      _stepOpen = false;
      notifyListeners();
    } catch (e) {
      if (isDisposed) return;
      _previewError = e;
      notifyListeners();
      return;
    }
    await _refreshPreview();
  }

  /// Updates the current recipe from slider movement or Reset.
  void setRecipe(RawDevelopRecipe next) {
    if (next == _recipe) return;
    final control = _changedControl(_recipe, next);
    final step = _RawStep(next, control);
    if (_stepOpen &&
        control != null &&
        !canRedo &&
        _steps[_stepIndex].control == control) {
      _steps[_stepIndex] = step;
    } else {
      _push(step);
    }
    _stepOpen = control != null;
    _show(next);
  }

  /// Closes the current slider drag into one undo step.
  void endAdjusting() {
    _stepOpen = false;
  }

  /// Moves one step back in session history.
  void undo() {
    if (!canUndo) return;
    _stepIndex--;
    _stepOpen = false;
    _show(_steps[_stepIndex].recipe);
  }

  /// Replays one undone step.
  void redo() {
    if (!canRedo) return;
    _stepIndex++;
    _stepOpen = false;
    _show(_steps[_stepIndex].recipe);
  }

  /// Toggles Show original on or off.
  void toggleOriginal() => setShowingOriginal(!_showingOriginal);

  /// Sets whether the neutral undeveloped look is shown for comparison.
  void setShowingOriginal(bool showing) {
    if (_showingOriginal == showing) return;
    _showingOriginal = showing;
    notifyListeners();
    if (showing && _original == null && !_loadingOriginal) {
      unawaited(_loadOriginalPreview());
    }
  }

  /// Toggles Auto development. Returns false when Auto found nothing to change.
  Future<bool> toggleAuto() async {
    if (_autoLoading) return true;
    if (isAutoOn) {
      final previous = _beforeAuto ?? const RawDevelopRecipe();
      _autoApplied = null;
      _beforeAuto = null;
      _push(_RawStep(previous, null));
      _stepOpen = false;
      _show(previous);
      return true;
    }

    RawDevelopRecipe computed;
    if (_auto != null) {
      computed = _auto!;
    } else {
      _autoLoading = true;
      notifyListeners();
      try {
        final result = await autoDevelop(relPath, serial: serial);
        if (isDisposed) return false;
        _auto = result.recipe;
        computed = result.recipe;
      } finally {
        _autoLoading = false;
        notifyListeners();
      }
    }

    if (computed.isIdentity) {
      return false;
    }
    _beforeAuto = _recipe;
    _autoApplied = computed;
    _push(_RawStep(computed, null));
    _stepOpen = false;
    _show(computed);
    return true;
  }

  /// Saves the small JSON development recipe beside the RAW photo without
  /// modifying the original RAW file.
  Future<RawDevelopRecipe> saveRecipe() async {
    _isSaving = true;
    notifyListeners();
    try {
      final saved = await saveRecipeCall(relPath, _recipe, serial: serial);
      if (!isDisposed) {
        _savedRecipe = saved;
        _recipe = saved;
      }
      return saved;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Renders and saves a full-size developed JPEG copy beside the RAW photo,
  /// returning the copy's relative path. The original RAW file is never touched.
  Future<String> exportCopy({String? destDir}) async {
    _isSaving = true;
    notifyListeners();
    try {
      final result = await exportCopyCall(
        relPath,
        _recipe,
        serial: serial,
        destDir: destDir,
      );
      return result.relPath;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  void _push(_RawStep step) {
    if (_stepIndex < _steps.length - 1) {
      _steps.removeRange(_stepIndex + 1, _steps.length);
    }
    _steps.add(step);
    _stepIndex = _steps.length - 1;
  }

  void _show(RawDevelopRecipe next) {
    _recipe = next;
    _showingOriginal = false;
    notifyListeners();
    _schedulePreview();
  }

  void _schedulePreview() {
    _timer?.cancel();
    if (debounce == Duration.zero) {
      unawaited(_refreshPreview());
      return;
    }
    _timer = Timer(debounce, () => unawaited(_refreshPreview()));
  }

  Future<void> _refreshPreview() async {
    if (_isPreviewing || isDisposed) return;
    final target = _recipe;
    if (_preview != null && _previewOf == target) return;

    _isPreviewing = true;
    _previewError = null;
    notifyListeners();
    try {
      final bytes = await loadPreview(relPath, target, serial: serial);
      if (isDisposed) return;
      _preview = bytes;
      _previewOf = target;
      if (target.isIdentity) {
        _original = bytes;
      }
    } catch (e) {
      if (isDisposed) return;
      _previewError = e;
    } finally {
      _isPreviewing = false;
      notifyListeners();
    }
    if (!isDisposed && _recipe != target) {
      unawaited(_refreshPreview());
    }
  }

  Future<void> _loadOriginalPreview() async {
    _loadingOriginal = true;
    try {
      final bytes = await loadPreview(
        relPath,
        const RawDevelopRecipe(),
        serial: serial,
      );
      if (isDisposed) return;
      _original = bytes;
      notifyListeners();
    } catch (_) {
      // Fall back to showing the current preview if the neutral compare fetch fails.
    } finally {
      _loadingOriginal = false;
    }
  }

  static String? _changedControl(RawDevelopRecipe a, RawDevelopRecipe b) {
    final changed = <String>[
      if (a.exposure != b.exposure) 'exposure',
      if (a.warmth != b.warmth) 'warmth',
      if (a.tint != b.tint) 'tint',
      if (a.highlights != b.highlights) 'highlights',
      if (a.whiteBalance != b.whiteBalance) 'whiteBalance',
    ];
    return changed.length == 1 ? changed.single : null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class _RawStep {
  const _RawStep(this.recipe, this.control);

  final RawDevelopRecipe recipe;
  final String? control;
}
