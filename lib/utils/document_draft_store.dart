import 'package:quark/models/document_draft.dart';
import 'package:quark/utils/document_draft_store_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/document_draft_store_memory.dart'
    as platform;

/// Where a device keeps unsaved document edits until their save lands (#5390).
///
/// Drafts belong to one Quark, named by `AppSettings.activeHost`, and one
/// account, named by `AppSettings.username`. Phones and desktops keep them as
/// encrypted files; the web app keeps them in memory, so they go with the tab.
/// Calls run one at a time in the order they are made, and none of them throws.
///
/// One account is signed in to a Quark at a time, so [forgetAccount] and
/// [forgetHost] also drop every later [write] for that Quark until
/// [openAccount]: a save timer that fires after a sign-out leaves nothing
/// behind. An expired session calls neither, so its drafts wait for the same
/// account to sign in again.
abstract interface class DocumentDraftStore {
  /// Keeps [draft], replacing the document's earlier one. Returns false when
  /// it was not kept: over `DocumentDraftConfig.maxDraftBytes`, dropped after
  /// a sign-out, or the disk or keystore failed. An earlier draft then stays.
  Future<bool> write(String host, String account, DocumentDraft draft);

  /// The draft of the document at [path], or null without a usable one. A
  /// damaged or expired draft is deleted; one whose key cannot be read right
  /// now is left for later.
  Future<DocumentDraft?> read(
    String host,
    String account, {
    required String path,
    String? serial,
  });

  /// Deletes the draft of the document at [path]. Returns false when it may
  /// still be there, because the disk or keystore failed.
  Future<bool> remove(
    String host,
    String account, {
    required String path,
    String? serial,
  });

  /// Accepts drafts from [account], now signed in to [host], and erases what
  /// any other account left there.
  Future<void> openAccount(String host, String account);

  /// Erases [account]'s drafts on [host], the key first.
  Future<void> forgetAccount(String host, String account);

  /// Erases every account's drafts on [host], the keys first.
  Future<void> forgetHost(String host);

  /// Carries the drafts of a Quark that moved from the address [from] to [to].
  /// A draft that cannot be carried over is erased, since nothing would look
  /// for it under the old address again.
  Future<void> moveHost(String from, String to);

  /// Deletes drafts past the age limit, and the oldest past the total size
  /// limit.
  Future<void> sweep();
}

/// Which account may write drafts on each Quark, shared by every
/// [DocumentDraftStore].
///
/// A Quark nobody has signed in to or out of since launch takes any account,
/// since a stored session signs in without saying so.
class DocumentDraftWriters {
  final Map<String, String?> _accounts = {};

  /// Lets only [account] write on [host].
  void open(String host, String account) => _accounts[host] = account;

  /// Lets nobody write on [host].
  void closeHost(String host) => _accounts[host] = null;

  /// Lets nobody write on [host], unless an account other than [account] has
  /// signed in since.
  void close(String host, String account) {
    if ((_accounts[host] ?? account) == account) closeHost(host);
  }

  /// Hands [from]'s account over to [to], and closes [from].
  void move(String from, String to) {
    if (_accounts.containsKey(from)) {
      _accounts[to] = _accounts[from];
    } else {
      _accounts.remove(to);
    }
    closeHost(from);
  }

  /// Whether [account] may write on [host].
  bool allows(String host, String account) =>
      !_accounts.containsKey(host) || _accounts[host] == account;
}

/// This platform's draft store. Overridable in tests.
DocumentDraftStore documentDraftStore = platform.documentDraftStorePlatform;
