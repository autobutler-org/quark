import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_preset_service.dart';
import 'package:quark/utils/photo_edit_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef PreviewPhotoAdjustmentsFn =
    Future<Uint8List> Function(
      String relPath,
      Map<String, double> adjustments, {
      String? serial,
      int maxSide,
    });
typedef SavePhotoAdjustmentsFn =
    Future<String> Function(
      String relPath,
      Map<String, double> adjustments, {
      String? serial,
      bool asCopy,
    });

/// State behind the light and color editor (#4204): the adjustments, the
/// preview the Quark drew for them, and the save; and the workflow around
/// them (#4205): the session's history with undo and redo, the original to
/// compare against, and the account's presets.
///
/// Every change is a step in [historyLabels], from the state the session
/// opened with at 0. A slider dragged is one step however far it moves: the
/// step stays open while the same slider moves and closes at
/// [endAdjusting]. Undo, redo and [goToStep] move along the steps; a change
/// made after an undo replaces the steps that were ahead. History lasts as
/// long as the controller: after Save, the saved photo is where the next
/// session starts.
///
/// The Quark draws every preview with the same formula it saves with, so
/// what the person sees is what Save writes. A preview is asked for once the
/// sliders rest for [debounce], and only one is in flight at a time: when it
/// comes back for adjustments that have moved on since, the next is asked
/// for straight away.
class PhotoAdjustController extends ChangeNotifier with SafeNotifier {
  PhotoAdjustController({
    required this.relPath,
    this.serial,
    this.loadPreview = FilesService.previewPhotoAdjustments,
    this.saveAdjustments = FilesService.savePhotoAdjustments,
    this.debounce = PhotoEditConfig.previewDebounce,
    this.listPresets = PhotoPresetService.listPresets,
    this.createPreset = PhotoPresetService.createPreset,
    this.renamePresetCall = PhotoPresetService.renamePreset,
    this.deletePresetCall = PhotoPresetService.deletePreset,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  final PreviewPhotoAdjustmentsFn loadPreview;
  final SavePhotoAdjustmentsFn saveAdjustments;

  /// How long the sliders rest before a preview is asked for.
  final Duration debounce;

  final Future<List<PhotoPreset>> Function() listPresets;
  final Future<PhotoPreset> Function(String name, PhotoAdjustments adjustments)
  createPreset;
  final Future<PhotoPreset> Function(String id, String name) renamePresetCall;
  final Future<void> Function(String id) deletePresetCall;

  /// The name of the step the session opens with.
  static const startLabel = 'Start';

  /// The extensions of the formats the Quark can save an edit over: the
  /// ones it encodes, JPEG and PNG. Any other photo is saved as a copy.
  static const _savesOver = {'jpg', 'jpeg', 'jpe', 'jfif', 'png'};

  PhotoAdjustments _adjustments = const PhotoAdjustments();
  final List<_Step> _steps = [
    const _Step(startLabel, PhotoAdjustments(), null),
  ];
  int _stepIndex = 0;
  bool _stepOpen = false;
  Uint8List? _original;
  bool _showingOriginal = false;
  bool _loadingOriginal = false;
  List<PhotoPreset> _presets = const [];
  bool _presetsLoading = false;
  Object? _presetsError;
  Uint8List? _preview;
  PhotoAdjustments? _previewOf;
  Object? _previewError;
  bool _isPreviewing = false;
  bool _isSaving = false;
  Timer? _timer;

  /// The adjustments as they stand.
  PhotoAdjustments get adjustments => _adjustments;

  /// The latest preview, a JPEG, or null until the first one arrives.
  Uint8List? get preview => _preview;

  /// The preview to show: the photo as it opened while [showingOriginal]
  /// once it is drawn, and the edit otherwise.
  Uint8List? get shownPreview =>
      _showingOriginal ? (_original ?? _preview) : _preview;

  /// Whether the photo shows as it was when the session opened.
  bool get showingOriginal => _showingOriginal;

  /// Each step's name, the opening state's first.
  List<String> get historyLabels => [for (final step in _steps) step.label];

  /// The index of the step the photo shows.
  int get historyIndex => _stepIndex;

  /// Whether there is a step to go back to.
  bool get canUndo => _stepIndex > 0;

  /// Whether there is an undone step to replay.
  bool get canRedo => _stepIndex < _steps.length - 1;

  /// The account's presets, oldest first.
  List<PhotoPreset> get presets => _presets;

  /// Whether the presets are loading.
  bool get presetsLoading => _presetsLoading;

  /// What loading the presets failed with, or null.
  Object? get presetsError => _presetsError;

  /// What the latest preview request failed with, null when it did not.
  Object? get previewError => _previewError;

  /// Whether a preview is being drawn.
  bool get isPreviewing => _isPreviewing;

  /// Whether a save is running.
  bool get isSaving => _isSaving;

  /// Whether any adjustment is set, which is when there is anything to save
  /// or to discard.
  bool get hasChanges => !_adjustments.isIdentity;

  /// Whether the edit can be saved over the photo, rather than only as a
  /// copy.
  bool get canSaveOver {
    final dot = relPath.lastIndexOf('.');
    return dot >= 0 &&
        _savesOver.contains(relPath.substring(dot + 1).toLowerCase());
  }

  /// Asks for the first preview: the photo as it is.
  Future<void> load() => _refreshPreview();

  /// Replaces the adjustments as the sliders or Reset set them, as a step
  /// named after what changed: "Shadows +30" for one slider, "Reset" for
  /// none left set. A slider still moving changes its open step rather than
  /// adding one.
  void setAdjustments(PhotoAdjustments adjustments) {
    if (adjustments == _adjustments) return;
    final changed = [
      for (final adjustment in PhotoAdjustment.values)
        if (adjustments[adjustment] != _adjustments[adjustment]) adjustment,
    ];
    final slider = changed.length == 1 ? changed.single : null;
    final label = adjustments.isIdentity
        ? 'Reset'
        : slider != null
        ? '${slider.label} ${_signed(adjustments[slider])}'
        : 'Adjustments';
    final step = _Step(label, adjustments, slider);
    if (_stepOpen &&
        slider != null &&
        !canRedo &&
        _steps[_stepIndex].slider == slider) {
      _steps[_stepIndex] = step;
    } else {
      _push(step);
    }
    _stepOpen = slider != null;
    _show(adjustments);
  }

  /// Closes the step a slider drag has open, so the next move is a step of
  /// its own.
  void endAdjusting() => _stepOpen = false;

  /// Applies [preset]'s adjustments as one step, which the sliders can then
  /// move on from.
  void applyPreset(PhotoPreset preset) {
    if (preset.adjustments == _adjustments) return;
    _push(_Step('Preset ${preset.name}', preset.adjustments, null));
    _stepOpen = false;
    _show(preset.adjustments);
  }

  /// Goes back one step.
  void undo() {
    if (canUndo) goToStep(_stepIndex - 1);
  }

  /// Replays the step undone last.
  void redo() {
    if (canRedo) goToStep(_stepIndex + 1);
  }

  /// Goes back, or forward, to the step at [index].
  void goToStep(int index) {
    if (index < 0 || index >= _steps.length || index == _stepIndex) return;
    _stepIndex = index;
    _stepOpen = false;
    _show(_steps[index].adjustments);
  }

  /// Shows the photo as the session opened with it, or the edit again.
  void setShowingOriginal(bool showing) {
    if (showing == _showingOriginal) return;
    _showingOriginal = showing;
    notifyListeners();
    if (showing && _original == null) _loadOriginal();
  }

  /// Switches between the original and the edit.
  void toggleOriginal() => setShowingOriginal(!_showingOriginal);

  /// Loads the account's presets.
  Future<void> loadPresets() async {
    _presetsLoading = true;
    notifyListeners();
    try {
      final presets = await listPresets();
      if (isDisposed) return;
      _presets = List.unmodifiable(presets);
      _presetsError = null;
    } catch (e) {
      if (isDisposed) return;
      _presetsError = e;
    } finally {
      _presetsLoading = false;
      notifyListeners();
    }
  }

  /// Saves the adjustments as they stand as a preset called [name]. A
  /// failure is rethrown for the page to word.
  Future<void> savePreset(String name) async {
    final saved = await createPreset(name, _adjustments);
    if (isDisposed) return;
    _presets = List.unmodifiable([..._presets, saved]);
    notifyListeners();
  }

  /// Renames [preset] to [name]. A failure is rethrown for the page to word.
  Future<void> renamePreset(PhotoPreset preset, String name) async {
    final renamed = await renamePresetCall(preset.id, name);
    if (isDisposed) return;
    _presets = List.unmodifiable([
      for (final p in _presets) p.id == renamed.id ? renamed : p,
    ]);
    notifyListeners();
  }

  /// Deletes [preset]. A failure is rethrown for the page to word.
  Future<void> deletePreset(PhotoPreset preset) async {
    await deletePresetCall(preset.id);
    if (isDisposed) return;
    _presets = List.unmodifiable([
      for (final p in _presets)
        if (p.id != preset.id) p,
    ]);
    notifyListeners();
  }

  /// Adds [step] after the one showing, dropping any steps that were ahead.
  void _push(_Step step) {
    _steps
      ..removeRange(_stepIndex + 1, _steps.length)
      ..add(step);
    _stepIndex = _steps.length - 1;
  }

  /// Shows [adjustments], and asks for their preview once the sliders rest.
  void _show(PhotoAdjustments adjustments) {
    _adjustments = adjustments;
    notifyListeners();
    _timer?.cancel();
    _timer = Timer(debounce, _refreshPreview);
  }

  /// Draws the photo as it opened, for [showingOriginal], when no preview of
  /// it has come back yet.
  Future<void> _loadOriginal() async {
    if (_loadingOriginal) return;
    _loadingOriginal = true;
    try {
      final bytes = await loadPreview(
        relPath,
        const PhotoAdjustments().toJson(),
        serial: serial,
        maxSide: PhotoEditConfig.previewMaxSide,
      );
      if (isDisposed) return;
      _original = bytes;
      notifyListeners();
    } catch (e) {
      // The edit stays on screen; the next press tries again.
    } finally {
      _loadingOriginal = false;
    }
  }

  /// A slider's value as it reads beside the slider: "+30", "-5".
  static String _signed(double value) {
    final shown = (value * 100).round();
    return shown > 0 ? '+$shown' : '$shown';
  }

  /// Draws previews until one matches the adjustments as they stand. A call
  /// while one is in flight leaves it to that one.
  Future<void> _refreshPreview() async {
    if (_isPreviewing || isDisposed) return;
    if (_preview != null && _previewOf == _adjustments) return;
    _isPreviewing = true;
    notifyListeners();
    try {
      while (true) {
        final wanted = _adjustments;
        try {
          final bytes = await loadPreview(
            relPath,
            wanted.toJson(),
            serial: serial,
            maxSide: PhotoEditConfig.previewMaxSide,
          );
          if (isDisposed) return;
          _preview = bytes;
          _previewOf = wanted;
          if (wanted.isIdentity) _original ??= bytes;
          _previewError = null;
        } catch (e) {
          if (isDisposed) return;
          _previewError = e;
          return;
        }
        if (wanted == _adjustments) return;
        notifyListeners();
      }
    } finally {
      _isPreviewing = false;
      notifyListeners();
    }
  }

  /// Saves the edit, over the photo or [asCopy], and returns the path of
  /// the file that holds it. A failure is rethrown for the page to word.
  Future<String> save({required bool asCopy}) async {
    _isSaving = true;
    notifyListeners();
    try {
      return await saveAdjustments(
        relPath,
        _adjustments.toJson(),
        serial: serial,
        asCopy: asCopy,
      );
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// One step of an editing session: its name, the adjustments it leaves, and
/// the slider it moved when it moved exactly one.
class _Step {
  const _Step(this.label, this.adjustments, this.slider);

  final String label;
  final PhotoAdjustments adjustments;
  final PhotoAdjustment? slider;
}
