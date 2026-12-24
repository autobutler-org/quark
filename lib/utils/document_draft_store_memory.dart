import 'package:quark/models/document_draft.dart';
import 'package:quark/utils/document_draft_config.dart';
import 'package:quark/utils/document_draft_store.dart';

typedef _DraftKey = ({
  String host,
  String account,
  String? serial,
  String path,
});

/// The web app's drafts (#5390): held in memory for as long as the tab is open
/// and never written to browser storage.
class MemoryDocumentDraftStore implements DocumentDraftStore {
  /// Creates an empty store. Tests may pass their own clock as [now].
  MemoryDocumentDraftStore({DateTime Function() now = DateTime.now})
    : _now = now;

  final DateTime Function() _now;
  final Map<_DraftKey, DocumentDraft> _drafts = {};
  final DocumentDraftWriters _writers = DocumentDraftWriters();

  @override
  Future<bool> write(String host, String account, DocumentDraft draft) async {
    if (!_writers.allows(host, account) ||
        draft.bytes.length > DocumentDraftConfig.maxDraftBytes) {
      return false;
    }
    final key = (
      host: host,
      account: account,
      serial: draft.serial,
      path: draft.path,
    );
    _drafts[key] = draft;
    _prune(keep: key);
    return true;
  }

  @override
  Future<DocumentDraft?> read(
    String host,
    String account, {
    required String path,
    String? serial,
  }) async {
    _prune();
    return _drafts[(host: host, account: account, serial: serial, path: path)];
  }

  @override
  Future<bool> remove(
    String host,
    String account, {
    required String path,
    String? serial,
  }) async {
    _drafts.remove((host: host, account: account, serial: serial, path: path));
    return true;
  }

  @override
  Future<void> openAccount(String host, String account) async {
    _writers.open(host, account);
    _drafts.removeWhere((key, _) => key.host == host && key.account != account);
  }

  @override
  Future<void> forgetAccount(String host, String account) async {
    _writers.close(host, account);
    _drafts.removeWhere((key, _) => key.host == host && key.account == account);
  }

  @override
  Future<void> forgetHost(String host) async {
    _writers.closeHost(host);
    _drafts.removeWhere((key, _) => key.host == host);
  }

  @override
  Future<void> moveHost(String from, String to) async {
    if (from == to) return;
    _writers.move(from, to);
    final moving = _drafts.keys.where((key) => key.host == from).toList();
    for (final key in moving) {
      final draft = _drafts.remove(key)!;
      _drafts[(
            host: to,
            account: key.account,
            serial: key.serial,
            path: key.path,
          )] =
          draft;
    }
  }

  @override
  Future<void> sweep() async => _prune();

  void _prune({_DraftKey? keep}) {
    final oldest = _now().subtract(DocumentDraftConfig.maxAge);
    _drafts.removeWhere((_, draft) => draft.writtenAt.isBefore(oldest));
    var total = _drafts.values.fold(
      0,
      (sum, draft) => sum + draft.bytes.length,
    );
    final byAge = _drafts.entries.toList()
      ..sort((a, b) => a.value.writtenAt.compareTo(b.value.writtenAt));
    for (final MapEntry(:key, value: draft) in byAge) {
      if (total <= DocumentDraftConfig.maxTotalBytes) return;
      if (key == keep) continue;
      _drafts.remove(key);
      total -= draft.bytes.length;
    }
  }
}

/// The web app's draft store.
final DocumentDraftStore documentDraftStorePlatform =
    MemoryDocumentDraftStore();
