import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_channels_service.dart';
import 'package:quark/services/chat_channel_keys_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:sodium/sodium_sumo.dart';

/// Opens, shares and rotates channel keys for the signed-in account (#2417).
///
/// A channel's messages are encrypted under a key the Quark never sees. Each
/// version of it reaches a member as a grant: the key sealed to their X-Wing
/// key (#5244) and signed by the member who shared it. This controller does the
/// client's half:
///
/// - [ensureKeys] fetches this account's grants, rejects any whose signature
///   fails or that won't open (handing it back to the Quark, so a member
///   refills it), and keeps the opened keys in memory by version. When the channel
///   has no key yet (a new channel, or `general` on a new Quark) or needs
///   rotating because someone left, it creates the next version; and when it
///   holds a version other members lack, it seals and signs grants for them.
/// - Until a member shares the current version, the channel is [isWaiting]:
///   "Waiting for a member to share the key", not an error. [regenerate]
///   is an admin's way out of that wait: it mints the next version and
///   grants it to every member with published keys (#3455).
/// - [start] follows `chat_key_needed`, so a member added through a group
///   gets their grants from whoever is online, and `chat_key_granted`, so a
///   waiting channel opens as soon as its grant lands.
///
/// Messages (#2418) call [keyFor] with the version a message names and
/// encrypt new ones under [currentVersion]. No opened key is ever written to
/// disk. On native the grants are kept as the Quark served them, still sealed
/// to this account, in [ChatReadCacheController] (#5430): when [ensureKeys]
/// can't reach the Quark it verifies and opens those instead, so a channel
/// read before can be read, and written to, offline. Nothing is created,
/// shared or handed back from kept grants; the next [ensureKeys] that gets
/// through does that.
///
/// In an anonymous channel (#2949) this account is its pseudonym, the
/// channel's `selfId`, wherever it would otherwise be its account id: the
/// recipient its own grants are signed over and checked against, and the
/// actor of the events it signs. [selfIdIn] is that id; the channel list
/// supplies it, read once for a channel this controller hasn't seen.
///
/// There it also seals, opens and signs with keys of its own for that channel
/// alone, [ChatCrypto.channelIdentity], never the account's, which would tie
/// the pseudonym to the account. It publishes their public halves once per
/// session, for every anonymous channel as soon as a channel list names it,
/// so a new member is granted the key whenever any holder is online. A
/// channel the list leaves out, as one an admin manages without being in it,
/// is asked about by publishing: the Quark answers the pseudonym, or that the
/// channel isn't anonymous.
class ChatChannelKeysController extends ChangeNotifier {
  /// Builds a controller. Every collaborator has a real default; tests pass
  /// fakes.
  ChatChannelKeysController({
    ChatIdentity? Function()? identity,
    ChatCrypto? Function()? crypto,
    int? Function()? userId,
    Future<ChatChannelKeys> Function(int channelId)? fetchKeys,
    Future<ChatChannelEvent?> Function(
      int channelId,
      int version,
      Uint8List sealedKey,
      Uint8List signature,
    )?
    createVersion,
    Future<ChatChannelEvent?> Function(
      int channelId,
      int version,
      Uint8List sealedKey,
      Uint8List signature,
    )?
    regenerateVersion,
    Future<ChatPendingGrants> Function(int channelId)? fetchPending,
    Future<void> Function(int channelId, List<ChatGrantUpload> grants)?
    uploadGrants,
    Future<void> Function(int channelId, int eventId, Uint8List signature)?
    signEvent,
    Future<void> Function(int channelId, int version)? rejectGrant,
    Future<List<ChatChannel>> Function()? listChannels,
    Future<int?> Function(int channelId, ChatPublicKeys keys)? putChannelKeys,
    Future<void> Function()? republishKeys,
    ChatIdentityTrustStore? trustStore,
    ChatReadCacheController? readCache,
  }) : _cache = readCache ?? ChatReadCacheController.instance,
       _republishKeys =
           republishKeys ?? ChatKeysController.instance.republishKeys,
       _identity = identity ?? (() => ChatKeysController.instance.identity),
       _crypto = crypto ?? (() => ChatKeysController.instance.crypto),
       _userId = userId ?? (() => AppSettings.instance.userId.value),
       _fetchKeys = fetchKeys ?? ChatChannelKeysService.fetchKeys,
       _createVersion = createVersion ?? ChatChannelKeysService.createVersion,
       _regenerateVersion =
           regenerateVersion ?? ChatChannelKeysService.regenerateVersion,
       _fetchPending = fetchPending ?? ChatChannelKeysService.fetchPending,
       _uploadGrants = uploadGrants ?? ChatChannelKeysService.uploadGrants,
       _signEvent = signEvent ?? ChatChannelKeysService.signEvent,
       _rejectGrant = rejectGrant ?? ChatChannelKeysService.rejectGrant,
       _listChannels = listChannels ?? ChatChannelsService.listChannels,
       _putChannelKeys =
           putChannelKeys ?? ChatChannelKeysService.putChannelKeys,
       _trustStore = trustStore ?? ChatIdentityTrustStore.instance {
    _trustStore.addListener(_onTrustChanged);
  }

  /// The app's controller.
  static final ChatChannelKeysController instance = ChatChannelKeysController();

  /// The most grants sent in one upload, the Quark's cap.
  static const maxGrantsPerUpload = 256;

  final ChatIdentity? Function() _identity;
  final ChatCrypto? Function() _crypto;
  final int? Function() _userId;
  final Future<ChatChannelKeys> Function(int channelId) _fetchKeys;
  final Future<ChatChannelEvent?> Function(
    int channelId,
    int version,
    Uint8List sealedKey,
    Uint8List signature,
  )
  _createVersion;
  final Future<ChatChannelEvent?> Function(
    int channelId,
    int version,
    Uint8List sealedKey,
    Uint8List signature,
  )
  _regenerateVersion;
  final Future<ChatPendingGrants> Function(int channelId) _fetchPending;
  final Future<void> Function(int channelId, List<ChatGrantUpload> grants)
  _uploadGrants;
  final Future<void> Function(int channelId, int eventId, Uint8List signature)
  _signEvent;
  final Future<void> Function(int channelId, int version) _rejectGrant;
  final Future<List<ChatChannel>> Function() _listChannels;
  final Future<int?> Function(int channelId, ChatPublicKeys keys)
  _putChannelKeys;
  final Future<void> Function() _republishKeys;
  final ChatIdentityTrustStore _trustStore;
  final ChatReadCacheController _cache;

  /// Each channel seen in a channel list: this account's pseudonym in an
  /// anonymous one, null in any other.
  final Map<int, int?> _selves = {};

  /// This account's identity in each anonymous channel, once its public keys
  /// are published.
  final Map<int, Future<ChatIdentity>> _channelIdentities = {};

  final Map<int, Map<int, SecureKey>> _keys = {};
  final Map<int, int> _current = {};
  final Set<int> _waiting = {};
  final Map<int, Set<int>> _keyMismatches = {};
  final Map<int, Future<bool>> _running = {};
  StreamSubscription<FileEvent>? _events;
  Listenable? _lockSignal;

  /// The opened key for [version] of [channelId], or null when this account
  /// has no verified grant of it. Owned here: don't dispose it.
  SecureKey? keyFor(int channelId, int version) => _keys[channelId]?[version];

  /// The channel's newest key version as of the last [ensureKeys], 0 when
  /// unknown or none exists.
  int currentVersion(int channelId) => _current[channelId] ?? 0;

  /// The id this account binds and signs in [channelId]: its pseudonym in
  /// an anonymous channel (#2949), known from a channel list, and its
  /// account id otherwise. Null while signed out.
  int? selfIdIn(int channelId) => _selves[channelId] ?? _userId();

  /// Notes which of [channels] are anonymous and this account's pseudonym in
  /// each, from a channel list just loaded, and publishes this account's
  /// keys for each anonymous one it is in while chat is unlocked. An
  /// anonymous channel listed without a pseudonym, one an admin is not in,
  /// stays unknown.
  void rememberChannels(Iterable<ChatChannel> channels) {
    final identity = _identity();
    final crypto = _crypto();
    for (final c in channels) {
      if (!c.anonymous) {
        _selves[c.id] = null;
        continue;
      }
      final self = c.selfId;
      if (self == null) continue;
      _selves[c.id] = self;
      if (identity == null || crypto == null) continue;
      unawaited(
        _channelIdentity(c.id, identity, crypto).then<void>(
          (_) {},
          onError: (Object e) => debugPrint(
            '[chat_channel_keys_controller.dart] keys for channel ${c.id} '
            'not published: $e',
          ),
        ),
      );
    }
  }

  /// Whether the last [ensureKeys] found no grant of the current version yet.
  bool isWaiting(int channelId) => _waiting.contains(channelId);

  /// Account ids in [channelId] whose identity key failed local pin
  /// verification when sending or accepting a key grant (#2748).
  Set<int> keyMismatchesIn(int channelId) =>
      Set.unmodifiable(_keyMismatches[channelId] ?? const <int>{});

  /// Whether [channelId] has any blocked member or granter key mismatch.
  bool hasKeyMismatch(int channelId) =>
      _keyMismatches[channelId]?.isNotEmpty ?? false;

  /// Clears a recorded key mismatch for [userId] in [channelId].
  void clearChannelMismatch(int channelId, int userId) {
    final users = _keyMismatches[channelId];
    if (users == null || !users.remove(userId)) return;
    if (users.isEmpty) _keyMismatches.remove(channelId);
    notifyListeners();
  }

  /// Brings [channelId]'s keys up to date and returns whether it is waiting
  /// for a member to share the current version.
  ///
  /// Calls for the same channel share one run. Chat must be unlocked
  /// (`ChatKeysController.isUnlocked`); a locked one throws [StateError].
  Future<bool> ensureKeys(int channelId) =>
      _running[channelId] ??= _ensure(channelId).whenComplete(() {
        // A block body: returning the removed future would make this wait on
        // itself.
        _running.remove(channelId);
      });

  /// Follows the events that ask this client to act, and forgets every key
  /// when chat locks. Call once at startup; the arguments are for tests.
  void start({Stream<FileEvent>? events, Listenable? lockSignal}) {
    _events ??= (events ?? EventsService.instance.events).listen(_onEvent);
    _lockSignal ??= (lockSignal ?? ChatKeysController.instance)
      ..addListener(_onLockChanged);
  }

  /// Signs [event], which this account made: the membership screen calls it
  /// with the event a member change returned. Check [event]'s payload says
  /// what you did before signing it.
  Future<void> signEvent(ChatChannelEvent event) async {
    final (account, crypto, userId) = _unlocked();
    final (me, identity) = await _selfIn(
      event.channelId,
      account,
      crypto,
      userId,
    );
    if (event.actorId != me) {
      throw ArgumentError('event ${event.id} is not this account\'s');
    }
    await _signEvent(
      event.channelId,
      event.id,
      crypto.sign(_eventMessage(crypto, event), identity),
    );
  }

  /// Signs [event] when it records giving account [userId] or group
  /// [groupId] [permissions] (removing its row when [permissions] is null),
  /// which is what this account just asked for. Anything else, or a failure to sign, is
  /// logged and left unsigned, so every member sees the line as unverified;
  /// the change itself already happened.
  ///
  /// Then, unless this account just left, it runs [ensureKeys] on the
  /// channel, so a member it added gets their grants and a member it removed
  /// gets the key rotated as soon as the Quark accepts the change (#2624),
  /// rather than when `chat_key_needed` reaches some holder. That event stays
  /// the fallback, and a failure here is only logged.
  Future<void> signMemberChange(
    ChatChannelEvent? event, {
    int? userId,
    int? groupId,
    Set<ChatPermission>? permissions,
  }) async {
    if (event == null) return;
    if (!event.describesMemberChange(
      userId: userId,
      groupId: groupId,
      permissions: permissions,
    )) {
      debugPrint('chat: event ${event.id} does not match the change made');
      return;
    }
    try {
      await signEvent(event);
    } catch (e) {
      debugPrint('chat: could not sign event ${event.id}: $e');
    }
    // Removing the actor's own row is leaving. In an anonymous channel both
    // ids are the pseudonym.
    if (permissions == null && userId != null && userId == event.actorId) {
      return;
    }
    try {
      await ensureKeys(event.channelId);
    } catch (e) {
      debugPrint('chat: channel ${event.channelId} keys: $e');
    }
  }

  /// Whether [event] carries a valid signature by its actor, consistent with
  /// any locally pinned signing key for non-anonymous accounts (#2748). An
  /// unsigned or failing one is shown as unverified.
  bool verifyEvent(ChatChannelEvent event) {
    final crypto = _crypto();
    final signature = event.signature;
    final signKey = event.signerSignKey;
    if (crypto == null || signature == null || signKey == null) return false;
    if (event.actorId > 0 &&
        !_trustStore.matchesPinnedSignKey(event.actorId, signKey)) {
      return false;
    }
    return crypto.verify(_eventMessage(crypto, event), signature, signKey);
  }

  /// Signs a sealed channel resource reference with this account's signing key
  /// (or its per-channel anonymous identity in an anonymous channel, #5538).
  Future<({Uint8List signature, Uint8List signingPubKey})> signResource({
    required int channelId,
    required int keyVersion,
    required Uint8List nonce,
    required Uint8List ciphertext,
  }) async {
    final (account, crypto, userId) = _unlocked();
    final (_, identity) = await _selfIn(channelId, account, crypto, userId);
    final signature = crypto.sign(
      crypto.resourceSignMessage(
        channelId: channelId,
        keyVersion: keyVersion,
        nonce: nonce,
        ciphertext: ciphertext,
      ),
      identity,
    );
    return (
      signature: signature,
      signingPubKey: Uint8List.fromList(identity.sign.publicKey),
    );
  }

  /// Whether a channel resource carries a valid Ed25519 signature consistent
  /// with any locally pinned signing key for non-anonymous attachers (#5538).
  bool verifyResource({
    required int channelId,
    required int keyVersion,
    required int addedBy,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List? signature,
    required Uint8List? signingPubKey,
  }) {
    final crypto = _crypto();
    if (crypto == null || signature == null || signingPubKey == null) {
      return false;
    }
    if (addedBy > 0 &&
        !_trustStore.matchesPinnedSignKey(addedBy, signingPubKey)) {
      return false;
    }
    return crypto.verify(
      crypto.resourceSignMessage(
        channelId: channelId,
        keyVersion: keyVersion,
        nonce: nonce,
        ciphertext: ciphertext,
      ),
      signature,
      signingPubKey,
    );
  }

  /// Forgets every opened key and channel identity.
  void forget() {
    for (final identity in _channelIdentities.values) {
      identity.then((i) => i.dispose(), onError: (_) {});
    }
    _channelIdentities.clear();
    for (final versions in _keys.values) {
      for (final key in versions.values) {
        key.dispose();
      }
    }
    _keys.clear();
    _current.clear();
    _waiting.clear();
    _keyMismatches.clear();
    _selves.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _events?.cancel();
    _lockSignal?.removeListener(_onLockChanged);
    _trustStore.removeListener(_onTrustChanged);
    forget();
    super.dispose();
  }

  Future<bool> _ensure(int channelId) async {
    final (account, crypto, userId) = _unlocked();
    final int me;
    final ChatIdentity identity;
    ChatChannelKeys state;
    try {
      (me, identity) = await _selfIn(channelId, account, crypto, userId);
      state = await _fetchKeys(channelId);
    } on Object catch (e) {
      if (!isQuarkUnreachableError(e)) rethrow;
      return _ensureKept(channelId, account, crypto, userId, e);
    }
    await _reject(
      channelId,
      await _open(channelId, state.grants, identity, crypto, me),
    );
    var current = state.currentVersion;
    if (current == 0 || state.rotationNeeded) {
      if (await _create(
        channelId,
        current + 1,
        identity,
        crypto,
        me,
        _createVersion,
      )) {
        current++;
      } else {
        // Another member got there first; their grant comes to us.
        state = await _fetchKeys(channelId);
        await _reject(
          channelId,
          await _open(channelId, state.grants, identity, crypto, me),
        );
        current = state.currentVersion;
      }
    }
    if (_keys[channelId]?.isNotEmpty ?? false) {
      await _fillPending(channelId, identity, crypto);
    }
    _remember(channelId, current);
    _keep(channelId, state, isStale: current != state.currentVersion);
    return keyFor(channelId, current) == null;
  }

  /// Opens the grants of [channelId] kept on this device, when the Quark is
  /// out of reach (#5430), and returns whether the channel is waiting for its
  /// current version. Throws [failure], why the Quark wasn't reached, when
  /// none are kept or the channel isn't one this account is known to be in.
  ///
  /// A kept grant is verified like a fetched one. One that fails stays
  /// unopened and is not handed back: that needs the Quark.
  Future<bool> _ensureKept(
    int channelId,
    ChatIdentity account,
    ChatCrypto crypto,
    int userId,
    Object failure,
  ) async {
    final kept = await _cache.readKeys(channelId);
    if (kept == null) throw failure;
    if (!_selves.containsKey(channelId)) {
      final channels = await _cache.readChannels();
      if (channels != null) rememberChannels(channels);
    }
    if (!_selves.containsKey(channelId)) throw failure;
    final self = _selves[channelId];
    // An anonymous channel's identity comes from the account's seeds and the
    // channel id alone. It is not kept as published: that is the next
    // reachable ensureKeys' to do.
    final identity = self == null
        ? account
        : crypto.channelIdentity(account, channelId);
    try {
      await _open(channelId, kept.grants, identity, crypto, self ?? userId);
    } finally {
      if (self != null) identity.dispose();
    }
    _remember(channelId, kept.currentVersion);
    return keyFor(channelId, kept.currentVersion) == null;
  }

  /// Keeps [state], what the Quark said of [channelId]'s keys, for reading
  /// offline. With [isStale], when this run made a version [state] doesn't
  /// list, it is read once more first; a failure keeps nothing new.
  void _keep(int channelId, ChatChannelKeys state, {bool isStale = false}) {
    if (!_cache.isOpen) return;
    if (!isStale) return _cache.saveKeys(channelId, state);
    unawaited(
      _fetchKeys(channelId).then<void>(
        (fresh) => _cache.saveKeys(channelId, fresh),
        onError: (Object e) => debugPrint(
          '[chat_channel_keys_controller.dart] keys of channel $channelId '
          'not kept: $e',
        ),
      ),
    );
  }

  /// Mints the next key version and grants it to every member with published
  /// chat keys, without waiting for a holder of the current one (#3455).
  /// The Quark refuses anyone who is not an admin. Messages under the
  /// previous version stay unreadable until a holder of that version shares
  /// it. A race to the same version falls through to [ensureKeys].
  Future<void> regenerate(int channelId) async {
    final (account, crypto, userId) = _unlocked();
    final (me, identity) = await _selfIn(channelId, account, crypto, userId);
    final state = await _fetchKeys(channelId);
    final version = state.currentVersion + 1;
    if (!await _create(
      channelId,
      version,
      identity,
      crypto,
      me,
      _regenerateVersion,
    )) {
      await ensureKeys(channelId);
      return;
    }
    await _fillPending(channelId, identity, crypto);
    _remember(channelId, version);
    _keep(channelId, state, isStale: true);
  }

  /// Records [version] as current and whether this account is still waiting
  /// on a grant of it.
  void _remember(int channelId, int version) {
    _current[channelId] = version;
    if (keyFor(channelId, version) == null) {
      _waiting.add(channelId);
    } else {
      _waiting.remove(channelId);
    }
    notifyListeners();
  }

  /// Verifies and opens this account's grants, skipping any already open, and
  /// returns the versions whose grant failed to verify or open.
  ///
  /// For non-anonymous channels, a grant whose granter's signing key differs
  /// from the local pin is refused without rejecting it back to the Quark,
  /// leaving the channel waiting and recording a key mismatch warning (#2748).
  Future<List<int>> _open(
    int channelId,
    List<ChatKeyGrant> grants,
    ChatIdentity identity,
    ChatCrypto crypto,
    int me,
  ) async {
    final versions = _keys.putIfAbsent(channelId, () => {});
    final failed = <int>[];
    for (final grant in grants) {
      if (versions.containsKey(grant.version)) continue;
      final message = crypto.grantMessage(
        channelId: channelId,
        version: grant.version,
        userId: me,
        sealedKey: grant.sealedKey,
      );
      if (grant.userId != me ||
          !crypto.verify(message, grant.signature, grant.granterSignKey)) {
        debugPrint(
          '[chat_channel_keys_controller.dart] rejected grant of version '
          '${grant.version} in channel $channelId: bad signature',
        );
        if (grant.userId == me) failed.add(grant.version);
        continue;
      }
      if (me > 0 && grant.grantedBy > 0 && grant.grantedBy != me) {
        final observation = await _trustStore.observeSignKey(
          grant.grantedBy,
          grant.granterSignKey,
        );
        if (observation == ChatKeyObservation.changed) {
          debugPrint(
            '[chat_channel_keys_controller.dart] refused grant of version '
            '${grant.version} in channel $channelId: identity key changed for '
            'user ${grant.grantedBy}',
          );
          _recordKeyMismatch(channelId, grant.grantedBy);
          continue;
        }
      }
      try {
        versions[grant.version] = crypto.channelKeyFromBytes(
          crypto.openSealed(grant.sealedKey, identity),
        );
      } on Object catch (e) {
        debugPrint(
          '[chat_channel_keys_controller.dart] grant of version '
          '${grant.version} in channel $channelId won\'t open: $e',
        );
        failed.add(grant.version);
      }
    }
    return failed;
  }

  /// Hands back each grant in [versions] so another member refills it: grants
  /// are first-write-wins, so a useless one would otherwise stay forever
  /// (#2486). Best effort; the channel just keeps waiting if it fails.
  Future<void> _reject(int channelId, List<int> versions) async {
    for (final version in versions) {
      try {
        await _rejectGrant(channelId, version);
      } on Object catch (e) {
        debugPrint(
          '[chat_channel_keys_controller.dart] couldn\'t reject grant of '
          'version $version in channel $channelId: $e',
        );
      }
    }
  }

  /// Creates [version] with our own grant, and signs its event. [post] is
  /// the route: the ordinary one, or an admin's regenerate. False when
  /// another member created it first.
  Future<bool> _create(
    int channelId,
    int version,
    ChatIdentity identity,
    ChatCrypto crypto,
    int me,
    Future<ChatChannelEvent?> Function(
      int channelId,
      int version,
      Uint8List sealedKey,
      Uint8List signature,
    )
    post,
  ) async {
    final key = crypto.newChannelKey();
    final sealed = crypto.seal(key.extractBytes(), identity.kem.publicKey);
    final signature = crypto.sign(
      crypto.grantMessage(
        channelId: channelId,
        version: version,
        userId: me,
        sealedKey: sealed,
      ),
      identity,
    );
    ChatChannelEvent? event;
    try {
      try {
        event = await post(channelId, version, sealed, signature);
      } on ApiException catch (e) {
        // 404 is "no chat keys for that account": the Quark lacks the
        // caller's X-Wing key, as when publishing it at startup failed
        // (#5244). Publish it again and retry once.
        if (e.statusCode != 404) rethrow;
        if (_selves[channelId] == null) {
          await _republishKeys();
        } else {
          await _putChannelKeys(channelId, identity.publicKeys);
        }
        event = await post(channelId, version, sealed, signature);
      }
    } catch (_) {
      key.dispose();
      rethrow;
    }
    if (event == null) {
      key.dispose();
      return false;
    }
    _keys.putIfAbsent(channelId, () => {})[version]?.dispose();
    _keys[channelId]![version] = key;
    // Sign only what we just did.
    if (event.kind == ChatChannelEvent.keyCreated &&
        event.actorId == me &&
        event.data['version'] == version) {
      await _signEvent(
        channelId,
        event.id,
        crypto.sign(_eventMessage(crypto, event), identity),
      );
    }
    return true;
  }

  /// Seals and signs every version we hold for the members who lack it.
  ///
  /// For non-anonymous accounts (`userId > 0`), checks the recipient's X-Wing
  /// key against [_trustStore] first and refuses to seal or upload a grant
  /// when the key differs from the local pin (#2748).
  Future<void> _fillPending(
    int channelId,
    ChatIdentity identity,
    ChatCrypto crypto,
  ) async {
    final pending = await _fetchPending(channelId);
    final uploads = <ChatGrantUpload>[];
    for (final p in pending.pending) {
      final key = keyFor(channelId, p.version);
      final kemPublicKey = p.kemPublicKey;
      if (key == null || kemPublicKey == null) continue;
      if (p.userId > 0) {
        final observation = await _trustStore.observeKemKey(
          p.userId,
          kemPublicKey,
        );
        if (observation == ChatKeyObservation.changed) {
          debugPrint(
            '[chat_channel_keys_controller.dart] refused grant for user '
            '${p.userId} in channel $channelId: identity key changed',
          );
          _recordKeyMismatch(channelId, p.userId);
          continue;
        }
      }
      final sealed = crypto.seal(key.extractBytes(), kemPublicKey);
      uploads.add(
        ChatGrantUpload(
          version: p.version,
          userId: p.userId,
          sealedKey: sealed,
          signature: crypto.sign(
            crypto.grantMessage(
              channelId: channelId,
              version: p.version,
              userId: p.userId,
              sealedKey: sealed,
            ),
            identity,
          ),
        ),
      );
    }
    for (var i = 0; i < uploads.length; i += maxGrantsPerUpload) {
      final end = i + maxGrantsPerUpload;
      await _uploadGrants(
        channelId,
        uploads.sublist(i, end < uploads.length ? end : uploads.length),
      );
    }
  }

  Uint8List _eventMessage(ChatCrypto crypto, ChatChannelEvent event) =>
      crypto.eventMessage(
        channelId: event.channelId,
        eventId: event.id,
        actorId: event.actorId,
        kind: event.kind,
        payload: event.payload,
      );

  /// The account identity, the crypto and the account id, or [StateError]
  /// while chat is locked.
  (ChatIdentity, ChatCrypto, int) _unlocked() {
    final identity = _identity();
    final crypto = _crypto();
    final me = _userId();
    if (identity == null || crypto == null || me == null) {
      throw StateError('chat is locked');
    }
    return (identity, crypto, me);
  }

  /// The id this account binds in [channelId] and the identity it seals,
  /// opens and signs with there: its pseudonym and channel identity in an
  /// anonymous channel, its account id and [account] in any other. A channel
  /// not in a list seen yet reads the channel list first; one the list
  /// leaves out, as one an admin manages without being in it, is asked
  /// about by publishing keys for it. A channel list that won't load is
  /// read again next time.
  Future<(int, ChatIdentity)> _selfIn(
    int channelId,
    ChatIdentity account,
    ChatCrypto crypto,
    int userId,
  ) async {
    if (!_selves.containsKey(channelId)) {
      try {
        rememberChannels(await _listChannels());
      } on Object catch (e) {
        debugPrint(
          '[chat_channel_keys_controller.dart] channel list not loaded: $e',
        );
      }
    }
    if (!_selves.containsKey(channelId)) {
      final derived = crypto.channelIdentity(account, channelId);
      final int? self;
      try {
        self = await _putChannelKeys(channelId, derived.publicKeys);
      } catch (_) {
        derived.dispose();
        rethrow;
      }
      _selves[channelId] = self;
      if (self == null || _channelIdentities.containsKey(channelId)) {
        derived.dispose();
      } else {
        _channelIdentities[channelId] = Future.value(derived);
      }
    }
    final self = _selves[channelId];
    if (self == null) return (userId, account);
    return (self, await _channelIdentity(channelId, account, crypto));
  }

  /// This account's identity in anonymous channel [channelId], derived and
  /// its public keys published the first time this session.
  Future<ChatIdentity> _channelIdentity(
    int channelId,
    ChatIdentity account,
    ChatCrypto crypto,
  ) => _channelIdentities[channelId] ??= () async {
    final derived = crypto.channelIdentity(account, channelId);
    try {
      final self = await _putChannelKeys(channelId, derived.publicKeys);
      if (self != null) _selves[channelId] = self;
      return derived;
    } catch (_) {
      derived.dispose();
      _channelIdentities.remove(channelId);
      rethrow;
    }
  }();

  void _onEvent(FileEvent event) {
    if (event.kind != 'chat_key_needed' && event.kind != 'chat_key_granted') {
      return;
    }
    final data = event.data;
    final channelId = data is Map ? (data['channelId'] as num?)?.toInt() : null;
    if (channelId == null || _identity() == null) return;
    ensureKeys(channelId).catchError((Object e) {
      // An admin hears every channel's events, including ones it isn't in.
      debugPrint(
        '[chat_channel_keys_controller.dart] channel $channelId keys: $e',
      );
      return true;
    });
  }

  void _recordKeyMismatch(int channelId, int userId) {
    final added = _keyMismatches.putIfAbsent(channelId, () => {}).add(userId);
    if (added) notifyListeners();
  }

  void _onTrustChanged() {
    var changed = false;
    for (final channelId in _keyMismatches.keys.toList()) {
      final users = _keyMismatches[channelId]!;
      final before = users.length;
      users.removeWhere((uid) => !_trustStore.hasMismatch(uid));
      if (users.length != before) changed = true;
      if (users.isEmpty) _keyMismatches.remove(channelId);
    }
    if (changed) notifyListeners();
  }

  void _onLockChanged() {
    if (_identity() == null &&
        (_keys.isNotEmpty ||
            _channelIdentities.isNotEmpty ||
            _keyMismatches.isNotEmpty)) {
      forget();
    }
  }
}
