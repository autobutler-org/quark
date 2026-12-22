import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Outcome of observing a member's public key against this device's local pin
/// store (#2748).
enum ChatKeyObservation {
  /// The key matches an unverified trust-on-first-use pin, was newly pinned on
  /// first sight, or belongs to a pseudonym that is not account-pinned.
  trusted,

  /// The key matches a pin the user explicitly verified out of band.
  verified,

  /// The key differs from the one pinned for this account on this device.
  /// The older pin is kept intact until the user explicitly re-verifies.
  changed,
}

/// Locally pinned chat identity public keys for one account (#2748).
@immutable
class ChatIdentityPin {
  /// Creates a pin record.
  const ChatIdentityPin({
    required this.userId,
    required this.pinnedAt,
    this.boxPublicKey,
    this.signPublicKey,
    this.kemPublicKey,
    this.verified = false,
    this.verifiedAt,
  });

  /// Account id (> 0).
  final int userId;

  /// Pinned X25519 key, if observed.
  final Uint8List? boxPublicKey;

  /// Pinned X-Wing key channel key grants are sealed to (#5244), if observed.
  final Uint8List? kemPublicKey;

  /// Pinned Ed25519 key used to verify grants and events, if observed.
  final Uint8List? signPublicKey;

  /// Whether the user explicitly confirmed the safety number for these keys.
  final bool verified;

  /// When this pin was first recorded or last replaced by re-verification.
  final DateTime pinnedAt;

  /// When [verified] was confirmed, or null when unverified.
  final DateTime? verifiedAt;

  /// Encodes this pin for local `SharedPreferences` storage.
  Map<String, dynamic> toJson() => {
    if (boxPublicKey != null) 'boxPublicKey': base64Encode(boxPublicKey!),
    if (signPublicKey != null) 'signPublicKey': base64Encode(signPublicKey!),
    if (kemPublicKey != null) 'kemPublicKey': base64Encode(kemPublicKey!),
    'verified': verified,
    'pinnedAt': pinnedAt.toUtc().toIso8601String(),
    if (verifiedAt != null) 'verifiedAt': verifiedAt!.toUtc().toIso8601String(),
  };

  /// Decodes a stored pin for [userId], or null when malformed.
  static ChatIdentityPin? fromJson(int userId, Map<String, dynamic> json) {
    try {
      final box = json['boxPublicKey'] as String?;
      final sign = json['signPublicKey'] as String?;
      final kem = json['kemPublicKey'] as String?;
      final pinnedAtRaw = json['pinnedAt'] as String?;
      if (pinnedAtRaw == null || (box == null && sign == null && kem == null)) {
        return null;
      }
      final verifiedAtRaw = json['verifiedAt'] as String?;
      return ChatIdentityPin(
        userId: userId,
        boxPublicKey: box == null ? null : base64Decode(box),
        signPublicKey: sign == null ? null : base64Decode(sign),
        kemPublicKey: kem == null ? null : base64Decode(kem),
        verified: json['verified'] == true,
        pinnedAt: DateTime.parse(pinnedAtRaw).toUtc(),
        verifiedAt: verifiedAtRaw == null
            ? null
            : DateTime.parse(verifiedAtRaw).toUtc(),
      );
    } on Object {
      return null;
    }
  }
}

/// Active mismatch recorded when the Quark served a key that differs from a
/// member's local pin (#2748).
@immutable
class ChatIdentityKeyMismatch {
  /// Creates a mismatch record.
  const ChatIdentityKeyMismatch({
    required this.userId,
    required this.wasVerified,
    required this.detectedAt,
    this.observedBoxPublicKey,
    this.observedSignPublicKey,
  });

  /// Account id whose presented key disagreed with the local pin.
  final int userId;

  /// Whether the overwritten-prevented pin had been explicitly verified.
  final bool wasVerified;

  /// When the mismatch was detected.
  final DateTime detectedAt;

  /// The mismatched X25519 key last presented, if any.
  final Uint8List? observedBoxPublicKey;

  /// The mismatched Ed25519 key last presented, if any.
  final Uint8List? observedSignPublicKey;
}

/// Persists trusted chat identity key pins locally per `(host, selfUserId)`
/// (#2748) so a compromised Quark cannot silently substitute a member's public
/// key.
///
/// Pins never leave this device: they live in `SharedPreferences` scoped by
/// active host and signed-in account id. Anonymous channel pseudonyms
/// (`userId <= 0`) are never pinned here because anonymous channels use
/// per-channel keys rather than account identities.
///
/// First observation of a member's key records a trust-on-first-use pin
/// (`verified: false`). If a later observation presents different key bytes,
/// the existing pin is preserved, an active [ChatIdentityKeyMismatch] is
/// recorded, listeners are notified, and the observation returns
/// [ChatKeyObservation.changed] so callers refuse to seal or accept grants
/// until the user explicitly calls [markVerified].
class ChatIdentityTrustStore extends ChangeNotifier {
  /// Creates a trust store. Collaborators default to app singletons; tests
  /// pass fakes or `persist: false`.
  ChatIdentityTrustStore({
    String? Function()? activeHost,
    int? Function()? selfUserId,
    Future<String?> Function(String key)? readStorage,
    Future<void> Function(String key, String value)? writeStorage,
    DateTime Function()? now,
    bool persist = true,
  }) : _activeHost = activeHost ?? (() => AppSettings.instance.activeHost),
       _selfUserId = selfUserId ?? (() => AppSettings.instance.userId.value),
       _readStorage = readStorage ?? _defaultReadStorage,
       _writeStorage = writeStorage ?? _defaultWriteStorage,
       _now = now ?? DateTime.now,
       _persist = persist;

  /// The app's shared trust store.
  static final ChatIdentityTrustStore instance = ChatIdentityTrustStore();

  /// The `SharedPreferences` key for pins belonging to [selfUserId] on [host].
  static String storageKey(String host, int selfUserId) =>
      'chat_identity_pins_v1:$selfUserId:${host.trim().toLowerCase()}';

  final String? Function() _activeHost;
  final int? Function() _selfUserId;
  final Future<String?> Function(String key) _readStorage;
  final Future<void> Function(String key, String value) _writeStorage;
  final DateTime Function() _now;
  final bool _persist;

  (String, int)? _loadedScope;
  (String, int)? _loadingScope;
  Future<void>? _loading;
  bool _started = false;

  final Map<int, ChatIdentityPin> _pins = {};
  final Map<int, ChatIdentityKeyMismatch> _mismatches = {};

  (String, int)? get _currentScope {
    final host = _activeHost()?.trim().toLowerCase();
    final selfId = _selfUserId();
    if (host == null || host.isEmpty || selfId == null) return null;
    return (host, selfId);
  }

  bool get _isScopeCurrent =>
      _currentScope != null && _loadedScope == _currentScope;

  /// Starts following active host and account changes, reloading pins for each
  /// `(host, selfUserId)` pair. Call once at startup.
  void start() {
    if (_started) return;
    _started = true;
    AppSettings.instance.sessionTokenNotifier.addListener(_onScopeChanged);
    AppSettings.instance.userId.addListener(_onScopeChanged);
    unawaited(reload());
  }

  /// Ensures pins for the current `(host, selfUserId)` scope are loaded.
  Future<void> ensureLoaded() async {
    final scope = _currentScope;
    if (scope == null) {
      if (_loadedScope != null || _pins.isNotEmpty || _mismatches.isNotEmpty) {
        _clearInMemory();
        notifyListeners();
      }
      return;
    }
    if (_loadedScope == scope && _loading == null) return;
    if (_loading != null && _loadingScope == scope) {
      await _loading;
      return;
    }
    await reload();
  }

  /// Discards in-memory pins and mismatches and loads the current scope from
  /// local storage.
  Future<void> reload() async {
    final scope = _currentScope;
    _clearInMemory();
    if (scope == null) {
      notifyListeners();
      return;
    }
    if (!_persist) {
      _loadedScope = scope;
      notifyListeners();
      return;
    }
    _loadingScope = scope;
    final run = _loadScope(scope);
    _loading = run;
    try {
      await run;
    } finally {
      if (identical(_loading, run)) {
        _loading = null;
        _loadingScope = null;
      }
    }
  }

  Future<void> _loadScope((String, int) scope) async {
    final raw = await _readStorage(storageKey(scope.$1, scope.$2));
    if (_currentScope != scope) return;
    _pins.clear();
    _mismatches.clear();
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          for (final entry in decoded.entries) {
            final uid = int.tryParse(entry.key);
            final value = entry.value;
            if (uid == null || uid <= 0 || value is! Map<String, dynamic>) {
              continue;
            }
            final pin = ChatIdentityPin.fromJson(uid, value);
            if (pin != null) _pins[uid] = pin;
          }
        }
      } on Object catch (e) {
        debugPrint(
          '[chat_identity_trust_store.dart] could not decode stored pins: $e',
        );
      }
    }
    _loadedScope = scope;
    notifyListeners();
  }

  /// Clears in-memory state without touching persistent storage.
  void clearInMemory() {
    _clearInMemory();
    notifyListeners();
  }

  void _clearInMemory() {
    _pins.clear();
    _mismatches.clear();
    _loadedScope = null;
  }

  /// Observes [boxKey] for account [userId], pinning on first sight or
  /// flagging a mismatch if it differs from the pinned X25519 key.
  Future<ChatKeyObservation> observeBoxKey(int userId, Uint8List boxKey) =>
      _observe(userId, boxKey: boxKey);

  /// Observes [kemKey] for account [userId], pinning on first sight or
  /// flagging a mismatch if it differs from the pinned X-Wing key (#5244).
  Future<ChatKeyObservation> observeKemKey(int userId, Uint8List kemKey) =>
      _observe(userId, kemKey: kemKey);

  /// Observes [signKey] for account [userId], pinning on first sight or
  /// flagging a mismatch if it differs from the pinned Ed25519 key.
  Future<ChatKeyObservation> observeSignKey(int userId, Uint8List signKey) =>
      _observe(userId, signKey: signKey);

  /// Observes every key in [keys] for account [userId].
  Future<ChatKeyObservation> observePublicKeys(
    int userId,
    ChatPublicKeys keys,
  ) => _observe(
    userId,
    boxKey: keys.boxPublicKey,
    signKey: keys.signPublicKey,
    kemKey: keys.kemPublicKey,
  );

  Future<ChatKeyObservation> _observe(
    int userId, {
    Uint8List? boxKey,
    Uint8List? signKey,
    Uint8List? kemKey,
  }) async {
    if (userId <= 0) return ChatKeyObservation.trusted;
    await ensureLoaded();
    if (!_isScopeCurrent) return ChatKeyObservation.trusted;

    final existing = _pins[userId];
    final boxMismatch =
        boxKey != null &&
        existing?.boxPublicKey != null &&
        !listEquals(existing!.boxPublicKey, boxKey);
    final signMismatch =
        signKey != null &&
        existing?.signPublicKey != null &&
        !listEquals(existing!.signPublicKey, signKey);
    final kemMismatch =
        kemKey != null &&
        existing?.kemPublicKey != null &&
        !listEquals(existing!.kemPublicKey, kemKey);

    if (boxMismatch || signMismatch || kemMismatch) {
      final previous = _mismatches[userId];
      _mismatches[userId] = ChatIdentityKeyMismatch(
        userId: userId,
        wasVerified: existing.verified,
        detectedAt: _now().toUtc(),
        observedBoxPublicKey: boxKey == null
            ? previous?.observedBoxPublicKey
            : Uint8List.fromList(boxKey),
        observedSignPublicKey: signKey == null
            ? previous?.observedSignPublicKey
            : Uint8List.fromList(signKey),
      );
      notifyListeners();
      return ChatKeyObservation.changed;
    }

    final nextBox =
        existing?.boxPublicKey ??
        (boxKey == null ? null : Uint8List.fromList(boxKey));
    final nextSign =
        existing?.signPublicKey ??
        (signKey == null ? null : Uint8List.fromList(signKey));
    final nextKem =
        existing?.kemPublicKey ??
        (kemKey == null ? null : Uint8List.fromList(kemKey));
    // A pin verified before #5244 never had its KEM key compared, so the
    // first one seen is only trusted on first use.
    final newKem = existing?.kemPublicKey == null && nextKem != null;
    final verified = (existing?.verified ?? false) && !newKem;
    final updated =
        existing == null ||
        (existing.boxPublicKey == null && nextBox != null) ||
        (existing.signPublicKey == null && nextSign != null) ||
        newKem;
    if (updated) {
      _pins[userId] = ChatIdentityPin(
        userId: userId,
        boxPublicKey: nextBox,
        signPublicKey: nextSign,
        kemPublicKey: nextKem,
        verified: verified,
        pinnedAt: existing?.pinnedAt ?? _now().toUtc(),
        verifiedAt: verified ? existing?.verifiedAt : null,
      );
      await _save();
      if (existing?.verified == true && !verified) notifyListeners();
    }
    return verified ? ChatKeyObservation.verified : ChatKeyObservation.trusted;
  }

  /// Explicitly accepts [keys] as the verified identity for [userId],
  /// replacing any older pin and clearing any active mismatch.
  Future<void> markVerified(int userId, ChatPublicKeys keys) async {
    if (userId <= 0) return;
    await ensureLoaded();
    if (!_isScopeCurrent) return;
    final now = _now().toUtc();
    _pins[userId] = ChatIdentityPin(
      userId: userId,
      boxPublicKey: Uint8List.fromList(keys.boxPublicKey),
      signPublicKey: Uint8List.fromList(keys.signPublicKey),
      kemPublicKey: keys.kemPublicKey == null
          ? null
          : Uint8List.fromList(keys.kemPublicKey!),
      verified: true,
      pinnedAt: now,
      verifiedAt: now,
    );
    _mismatches.remove(userId);
    await _save();
    notifyListeners();
  }

  /// Clears the verified flag for [userId] while keeping its pinned keys.
  Future<void> clearVerification(int userId) async {
    if (userId <= 0) return;
    await ensureLoaded();
    if (!_isScopeCurrent) return;
    final existing = _pins[userId];
    if (existing == null || !existing.verified) return;
    _pins[userId] = ChatIdentityPin(
      userId: userId,
      boxPublicKey: existing.boxPublicKey,
      signPublicKey: existing.signPublicKey,
      kemPublicKey: existing.kemPublicKey,
      verified: false,
      pinnedAt: existing.pinnedAt,
    );
    await _save();
    notifyListeners();
  }

  /// Current trust status for [userId] on this device.
  ChatMemberTrustStatus statusFor(int userId) {
    if (userId <= 0 || !_isScopeCurrent) {
      return ChatMemberTrustStatus.unverified;
    }
    if (_mismatches.containsKey(userId)) {
      return ChatMemberTrustStatus.changed;
    }
    if (_pins[userId]?.verified ?? false) {
      return ChatMemberTrustStatus.verified;
    }
    return ChatMemberTrustStatus.unverified;
  }

  /// Whether [userId] currently has an unresolved identity key mismatch.
  bool hasMismatch(int userId) =>
      userId > 0 && _isScopeCurrent && _mismatches.containsKey(userId);

  /// The active mismatch for [userId], or null when none.
  ChatIdentityKeyMismatch? mismatchFor(int userId) =>
      userId > 0 && _isScopeCurrent ? _mismatches[userId] : null;

  /// The stored pin for [userId], or null when none has been recorded yet.
  ChatIdentityPin? pinFor(int userId) =>
      userId > 0 && _isScopeCurrent ? _pins[userId] : null;

  /// Whether [signKey] agrees with [userId]'s pinned signing key, or true when
  /// [userId] is a pseudonym or has no pinned signing key yet.
  bool matchesPinnedSignKey(int userId, Uint8List signKey) {
    if (userId <= 0 || !_isScopeCurrent) return true;
    final pinned = _pins[userId]?.signPublicKey;
    if (pinned == null) return true;
    return listEquals(pinned, signKey);
  }

  Future<void> _save() async {
    if (!_persist) return;
    final scope = _currentScope;
    if (scope == null || _loadedScope != scope) return;
    final encoded = jsonEncode({
      for (final entry in _pins.entries) '${entry.key}': entry.value.toJson(),
    });
    await _writeStorage(storageKey(scope.$1, scope.$2), encoded);
  }

  void _onScopeChanged() {
    if (_currentScope != _loadedScope) {
      unawaited(reload());
    }
  }

  @override
  void dispose() {
    if (_started) {
      AppSettings.instance.sessionTokenNotifier.removeListener(_onScopeChanged);
      AppSettings.instance.userId.removeListener(_onScopeChanged);
      _started = false;
    }
    super.dispose();
  }

  static Future<String?> _defaultReadStorage(String key) async =>
      (await SharedPreferences.getInstance()).getString(key);

  static Future<void> _defaultWriteStorage(String key, String value) async {
    await (await SharedPreferences.getInstance()).setString(key, value);
  }
}
