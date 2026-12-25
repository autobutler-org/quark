import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_save_scheduler.dart';
import 'package:quark/utils/document_save_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show ConnectionMode;

/// Saves one open document: after a pause in typing, when the user asks, and
/// again by itself when a save fails (#5389).
///
/// The editor calls [markEdited] on every edit and [saveNow] when the user
/// saves, and shows [status]. Edits are counted, and a save lands the count
/// it was sent with, so an edit made during a save stays unsaved and is saved
/// next. One save runs at a time.
///
/// A [DocumentSaveFailureKind.transient] failure is retried with a doubling,
/// jittered backoff, and at once when the Quark is reachable again. A
/// [DocumentSaveFailureKind.refused] one stays as [failure], and holds
/// auto-save, until [saveNow]. With auto-save off only a save the user asked
/// for is retried, with the content it had when they asked.
///
/// Listeners hear a change of [status], [hasUnsavedEdits] or [lastSaved], not
/// every edit. [revision] counts those.
class DocumentSaveController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller that sends what [encode] returns through [save].
  /// The connection signals and timers default to the app's.
  DocumentSaveController({
    required Uint8List Function() encode,
    required Future<void> Function(Uint8List bytes) save,
    required ValueListenable<bool> autoSave,
    Stream<void>? reconnects,
    Listenable? connectionChanges,
    ConnectionMode? Function()? connectionMode,
    Timer Function(Duration, void Function()) createTimer = Timer.new,
    double Function()? randomFraction,
  }) : _encode = encode,
       _save = save,
       _autoSave = autoSave,
       _connectionChanges = connectionChanges ?? ConnectionController.instance,
       _connectionMode =
           connectionMode ?? (() => ConnectionController.instance.mode),
       _createTimer = createTimer,
       _randomFraction = randomFraction ?? Random().nextDouble {
    _countdown = AutoSaveScheduler(
      delay: DocumentSaveConfig.autoSaveDelay,
      onFire: _onCountdown,
      createTimer: createTimer,
    );
    _autoSave.addListener(_onAutoSaveChanged);
    _lastMode = _connectionMode();
    _connectionChanges.addListener(_onConnectionChanged);
    _reconnectSub = (reconnects ?? EventsService.instance.reconnects).listen(
      (_) => _onReconnected(),
    );
  }

  final Uint8List Function() _encode;
  final Future<void> Function(Uint8List bytes) _save;
  final ValueListenable<bool> _autoSave;
  final Listenable _connectionChanges;
  final ConnectionMode? Function() _connectionMode;
  final Timer Function(Duration, void Function()) _createTimer;
  final double Function() _randomFraction;

  late final AutoSaveScheduler _countdown;
  late final StreamSubscription<void> _reconnectSub;

  ConnectionMode? _lastMode;
  int _revision = 0;
  DocumentSnapshot? _lastSaved;
  String _baseSha256 = documentSha256(const []);

  /// The newest content the user asked to save that has not landed.
  DocumentSnapshot? _asked;

  /// The countdown ended while a save was in flight.
  bool _queued = false;
  Future<void>? _running;
  bool _saving = false;
  DocumentSaveFailure? _failure;
  int _attempts = 0;
  Timer? _retry;

  /// How many edits the document has taken since it was opened.
  int get revision => _revision;

  /// Whether there are edits the Quark does not have.
  bool get hasUnsavedEdits => _revision != (_lastSaved?.revision ?? 0);

  /// What the last save that landed sent, or null before the first.
  DocumentSnapshot? get lastSaved => _lastSaved;

  /// The SHA-256 of the copy on the Quark the edits start from: what
  /// [opened] was given, then what the last save that landed sent.
  String get baseSha256 => _baseSha256;

  /// Why the last save did not land, or null once one has.
  DocumentSaveFailure? get failure => _failure;

  /// What to show the user. A retry in flight still reads as waiting, so the
  /// status does not flicker with every attempt.
  DocumentSaveStatus get status => switch (_failure?.kind) {
    DocumentSaveFailureKind.refused => DocumentSaveStatus.failed,
    DocumentSaveFailureKind.transient => DocumentSaveStatus.waiting,
    null when _saving => DocumentSaveStatus.saving,
    null when hasUnsavedEdits => DocumentSaveStatus.unsaved,
    null => DocumentSaveStatus.saved,
  };

  /// The document as it stands.
  DocumentSnapshot snapshot() =>
      DocumentSnapshot(revision: _revision, bytes: _encode());

  /// Takes [bytes], as just loaded from the Quark, as the copy the edits start
  /// from. Empty for a new document.
  void opened(List<int> bytes) => _baseSha256 = documentSha256(bytes);

  /// Counts edits brought back from an earlier session, which started from the
  /// copy with [baseSha256]. An unknown one stands for an empty document, which
  /// no document with anything to lose matches.
  void restoredEdits(String? baseSha256) {
    _baseSha256 = baseSha256 ?? documentSha256(const []);
    markEdited();
  }

  /// Counts an edit and restarts the auto-save countdown.
  void markEdited() {
    final wasSaved = !hasUnsavedEdits;
    _revision++;
    if (_autoSave.value) _countdown.schedule();
    if (wasSaved) notifyListeners();
  }

  /// Saves because the user asked, clearing an earlier [failure]. Completes
  /// when the save has landed, with null, or failed, with the reason.
  Future<DocumentSaveFailure?> saveNow() async {
    _countdown.cancel();
    _asked = snapshot();
    _failure = null;
    _attempts = 0;
    notifyListeners();
    await _run();
    return _failure;
  }

  /// Stops the auto-save countdown until the next edit.
  void cancelAutoSave() => _countdown.cancel();

  /// Whether the editor may leave: see [AutoSaveScheduler.confirmLeave].
  /// Retries are held along with auto-save while [ask] is open.
  Future<bool> confirmLeave(Future<bool> Function() ask) async {
    _retry?.cancel();
    final leave = await _countdown.confirmLeave(
      isDirty: () => hasUnsavedEdits,
      ask: ask,
      resume: _autoSave.value,
    );
    if (leave || isDisposed || _saving) return leave;
    if (status == DocumentSaveStatus.waiting) {
      _scheduleRetry();
    } else if (_asked != null) {
      unawaited(_run());
    }
    return leave;
  }

  Future<void> _run() => _running ??= _countdown.track(_drain());

  Future<void> _drain() async {
    _retry?.cancel();
    _saving = true;
    notifyListeners();
    while (await _attempt() && _hasNext) {
      notifyListeners();
    }
    _saving = false;
    _running = null;
    notifyListeners();
  }

  bool get _hasNext =>
      !_countdown.isHeld &&
      (_asked != null || (_queued && _autoSave.value && hasUnsavedEdits));

  /// Sends one save. True once it has landed.
  Future<bool> _attempt() async {
    _queued = false;
    try {
      final sent = _autoSave.value ? snapshot() : _asked ?? snapshot();
      await _save(sent.bytes);
      if (isDisposed) return false;
      _lastSaved = sent;
      _baseSha256 = documentSha256(sent.bytes);
      if ((_asked?.revision ?? 0) <= sent.revision) _asked = null;
      _failure = null;
      _attempts = 0;
      return true;
    } catch (error) {
      if (!isDisposed) _onFailed(DocumentSaveFailure(error));
      return false;
    }
  }

  void _onFailed(DocumentSaveFailure failure) {
    if (failure.kind == DocumentSaveFailureKind.refused) {
      _asked = null;
      _failure = failure;
      return;
    }
    if (!_mayRetry) {
      _failure = null;
      return;
    }
    _failure = failure;
    _attempts++;
    if (!_countdown.isHeld) _scheduleRetry();
  }

  bool get _mayRetry => _autoSave.value || _asked != null;

  void _scheduleRetry() {
    _retry?.cancel();
    final ceiling = min(
      DocumentSaveConfig.retryInitial.inMilliseconds <<
          (_attempts - 1).clamp(0, 10),
      DocumentSaveConfig.retryMax.inMilliseconds,
    );
    _retry = _createTimer(
      Duration(milliseconds: max(1, (ceiling * _randomFraction()).round())),
      () => unawaited(_run()),
    );
  }

  void _onCountdown() {
    if (_saving) {
      _queued = true;
    } else if (_failure == null && hasUnsavedEdits) {
      unawaited(_run());
    }
  }

  void _onAutoSaveChanged() {
    if (_autoSave.value) return;
    _countdown.cancel();
    if (_saving || _mayRetry || status != DocumentSaveStatus.waiting) return;
    _retry?.cancel();
    _failure = null;
    notifyListeners();
  }

  void _onConnectionChanged() {
    final mode = _connectionMode();
    final changed = mode != _lastMode;
    _lastMode = mode;
    if (changed && mode != null && mode != ConnectionMode.offline) {
      _onReconnected();
    }
  }

  void _onReconnected() {
    _attempts = 0;
    if (_saving || _countdown.isHeld || status != DocumentSaveStatus.waiting) {
      return;
    }
    unawaited(_run());
  }

  @override
  void dispose() {
    _countdown.dispose();
    _retry?.cancel();
    _reconnectSub.cancel();
    _autoSave.removeListener(_onAutoSaveChanged);
    _connectionChanges.removeListener(_onConnectionChanged);
    super.dispose();
  }
}
