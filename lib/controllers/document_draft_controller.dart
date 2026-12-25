import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/document_save_controller.dart';
import 'package:quark/models/document_draft.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/document_draft_config.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/file_browser_path_utils.dart';

/// Keeps one open document's unsaved edits as a draft on this device until
/// they are saved or the user drops them (#5390).
///
/// The editor calls [edited] after every edit, [flush] when the app goes to
/// the background, [discard] when the user gives the edits up, and [dispose]
/// while the document can still be encoded. A save that lands removes the
/// draft, or rewrites it when newer edits are still unsaved, whether or not
/// auto-save is on.
///
/// The Quark and account are the ones signed in when the document was opened,
/// so a draft written while the app switches to another is still filed under
/// its own. Without either there are no drafts.
///
/// [path] follows a rename or move made in this app through [followMove].
class DocumentDraftController {
  /// Creates the drafts of the document at [path] on the drive with [serial],
  /// whose edits [saves] counts.
  DocumentDraftController({
    required String path,
    required String serial,
    required DocumentSaveController saves,
    DocumentDraftStore? store,
    DateTime Function() now = DateTime.now,
    Timer Function(Duration, void Function()) createTimer = Timer.new,
  }) : _path = toRootDir(path),
       _serial = serialOrNull(serial),
       _saves = saves,
       _store = store ?? documentDraftStore,
       _now = now,
       _createTimer = createTimer,
       _owner = _signedIn() {
    _saves.addListener(_onSavesChanged);
    _open.add(this);
  }

  static final Set<DocumentDraftController> _open = {};

  static ({String host, String account})? _signedIn() => switch ((
    AppSettings.instance.activeHost,
    AppSettings.instance.username,
  )) {
    (final host?, final account?) => (host: host, account: account),
    _ => null,
  };

  final DocumentSaveController _saves;
  final DocumentDraftStore _store;
  final DateTime Function() _now;
  final Timer Function(Duration, void Function()) _createTimer;
  final ({String host, String account})? _owner;

  String _path;
  String? _serial;
  Timer? _timer;
  bool _dropped = false;
  DocumentSnapshot? _landed;

  /// The edit and base the stored draft holds, or null without one.
  ({int revision, String base})? _stored;

  /// Where the document is now, without a leading slash.
  String get path => _path;

  /// The serial of the drive the document is on, or null for the internal one.
  String? get serial => _serial;

  /// The draft to offer over [onQuark], the document as just loaded, or null.
  /// One that says the same as the document is removed.
  Future<DocumentDraft?> pending(Uint8List onQuark) async {
    final owner = _owner;
    if (owner == null) return null;
    final draft = await _store.read(
      owner.host,
      owner.account,
      path: _path,
      serial: _serial,
    );
    if (draft == null) return null;
    if (listEquals(draft.bytes, onQuark) ||
        listEquals(draft.bytes, _saves.snapshot().bytes)) {
      _remove();
      return null;
    }
    return draft;
  }

  /// Counts [draft], now showing in the editor, as unsaved edits.
  void restored(DocumentDraft draft) {
    _dropped = false;
    _saves.restoredEdits(draft.baseSha256);
    _stored = (revision: _saves.revision, base: _saves.baseSha256);
  }

  /// Writes the draft shortly, unless a write is already on its way.
  void edited() {
    _dropped = false;
    if (_owner != null) {
      _timer ??= _createTimer(DocumentDraftConfig.writeDelay, flush);
    }
  }

  /// Writes the draft now if there are unsaved edits it does not hold.
  void flush() {
    _timer?.cancel();
    _timer = null;
    final owner = _owner;
    final holds = (revision: _saves.revision, base: _saves.baseSha256);
    if (owner == null ||
        _dropped ||
        !_saves.hasUnsavedEdits ||
        _stored == holds) {
      return;
    }
    _stored = holds;
    final draft = DocumentDraft(
      path: _path,
      serial: _serial,
      bytes: _saves.snapshot().bytes,
      baseSha256: holds.base,
      writtenAt: _now(),
    );
    unawaited(
      _store.write(owner.host, owner.account, draft).then((kept) {
        if (!kept && _stored == holds) _stored = null;
      }),
    );
  }

  /// Removes the draft because the user gave its edits up. Nothing is written
  /// again until the next edit.
  void discard() {
    _dropped = true;
    _remove();
  }

  void _remove() {
    _timer?.cancel();
    _timer = null;
    _stored = null;
    if (_owner case final owner?) {
      unawaited(
        _store.remove(owner.host, owner.account, path: _path, serial: _serial),
      );
    }
  }

  void _onSavesChanged() {
    final landed = _saves.lastSaved;
    if (identical(landed, _landed)) return;
    _landed = landed;
    _saves.hasUnsavedEdits ? flush() : _remove();
  }

  /// Follows the document to [path], where its edits were just saved under
  /// another name on the same drive (#5391).
  void savedAs(String path) => _path = toRootDir(path);

  /// Carries drafts along with a file or folder this app moved from [from] to
  /// [to]: every open document's, and the stored one of a document that is not
  /// open. A stored draft inside a moved folder stays under its old path, since
  /// drafts are filed under hashes and cannot be listed by folder.
  static Future<void> followMove(
    String from,
    String to, {
    String? fromSerial,
    String? toSerial,
  }) async {
    final oldPath = toRootDir(from);
    final newPath = toRootDir(to);
    final oldSerial = serialOrNull(fromSerial ?? '');
    final newSerial = serialOrNull(toSerial ?? '');
    var carried = false;
    for (final open in _open.where((open) => open._serial == oldSerial)) {
      final path = open._path;
      if (path != oldPath && !path.startsWith('$oldPath/')) continue;
      final unsaved = open._saves.hasUnsavedEdits;
      if (unsaved) open._remove();
      open._path = newPath + path.substring(oldPath.length);
      open._serial = newSerial;
      open.flush();
      carried |= unsaved && path == oldPath;
    }
    final owner = _signedIn();
    if (carried || owner == null || !oldPath.toLowerCase().endsWith('.qdoc')) {
      return;
    }
    final (:host, :account) = owner;
    final store = documentDraftStore;
    final draft = await store.read(
      host,
      account,
      path: oldPath,
      serial: oldSerial,
    );
    if (draft == null) return;
    final kept = await store.write(
      host,
      account,
      DocumentDraft(
        path: newPath,
        serial: newSerial,
        bytes: draft.bytes,
        baseSha256: draft.baseSha256,
        writtenAt: draft.writtenAt,
      ),
    );
    if (kept) {
      await store.remove(host, account, path: oldPath, serial: oldSerial);
    }
  }

  /// Writes what is still unsaved and stops. Call it before the document and
  /// its [DocumentSaveController] go.
  void dispose() {
    flush();
    _open.remove(this);
    _saves.removeListener(_onSavesChanged);
  }
}
