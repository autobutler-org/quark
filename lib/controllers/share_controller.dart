import 'package:flutter/foundation.dart';
import 'package:quark/controllers/share_target.dart';
import 'package:quark/models/path_grant.dart';
import 'package:quark/services/sharing_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef LoadPrincipalsFn = Future<SharePrincipals> Function();

/// State behind the share sheet (#1911): who has access to its [target], a
/// file or folder or a chat channel (#2422), who it can be shared with, and
/// changing either.
///
/// The [target] makes the calls; who can be shared with comes from
/// [SharingService] unless a test passes a fake. Every change is answered
/// with the whole access list, which replaces the state. Failures come back
/// raw; the host turns them into copy with `Errors`.
class ShareController extends ChangeNotifier with SafeNotifier {
  ShareController({
    required this.target,
    this.selfUsername,
    this.isAdmin = false,
    LoadPrincipalsFn loadPrincipals = SharingService.principals,
  }) : _loadPrincipals = loadPrincipals;

  /// What is being shared.
  final ShareTarget target;

  /// The signed-in account, whose own ownership it can't change unless it is
  /// an admin.
  final String? selfUsername;

  /// Whether the signed-in account is an admin.
  final bool isAdmin;

  final LoadPrincipalsFn _loadPrincipals;

  PathAccess? _access;
  SharePrincipals _principals = const SharePrincipals();
  Object? _error;
  final Set<String> _busy = {};

  /// Bumped by every load and every answered change, so a slow load cannot
  /// overwrite a newer answer.
  int _generation = 0;

  /// Whether the access has loaded.
  bool get hasLoaded => _access != null;

  /// Why the last load failed, or null. Raw; the host composes the copy.
  Object? get error => _error;

  /// Whether the signed-in account may change who has access.
  bool get canManage => _access?.canManage ?? false;

  /// Whether it may give the owner level.
  bool get canGrantOwner => _access?.canGrantOwner ?? false;

  /// For a chat channel, what the signed-in account may grant; null for a
  /// path, which shares levels.
  Set<ChatPermission>? get heldPermissions => target.heldPermissions;

  /// Key suffixes of principals with a change in flight.
  Set<String> get busyKeys => Set.unmodifiable(_busy);

  /// Everyone with access, as the sheet shows them: access set on the item,
  /// then access inherited from the folders it is in.
  List<GrantItem> get grants {
    final access = _access;
    if (access == null) return const [];
    return [
      for (final grant in access.grants)
        GrantItem(
          principal: principalFor(grant),
          level: levelFor(grant.level),
          permissions: grant.permissions,
          inheritedFrom: grant.from == access.relPath
              ? null
              : folderName(grant.from),
        ),
    ];
  }

  /// Everyone the item can be shared with: groups, `everyone` first, then
  /// accounts. A principal in [lockedKeys] is left out, so the share form
  /// can't change what its locked row can't.
  List<PrincipalItem> get principals {
    final locked = lockedKeys;
    return [
      for (final group in _principals.groups)
        PrincipalItem(
          kind: PrincipalKind.group,
          id: group.id,
          name: group.name,
          isBuiltin: group.builtin,
        ),
      for (final user in _principals.users)
        PrincipalItem(
          kind: PrincipalKind.user,
          id: user.id,
          name: user.username,
        ),
    ].where((principal) => !locked.contains(principal.keySuffix)).toList();
  }

  /// The faces the share sheet offers in one tap (#5873): everyone in
  /// [principals] but the signed-in account, accounts before groups, since a
  /// person is who most things are shared with.
  List<PrincipalItem> get people {
    final others = principals.where(
      (p) => p.kind != PrincipalKind.user || p.name != selfUsername,
    );
    return [
      ...others.where((p) => p.kind == PrincipalKind.user),
      ...others.where((p) => p.kind == PrincipalKind.group),
    ];
  }

  /// Key suffixes of everyone with access of their own, set on the item or
  /// inherited from a folder it is in.
  Set<String> get sharedKeys => {
    for (final grant in grants) grant.principal.keySuffix,
  };

  /// Rows the signed-in account can't change: those the [target] fixes, and
  /// its own ownership set on the item unless it is an admin. The Quark
  /// refuses that change, so no one locks themselves out by accident.
  Set<String> get lockedKeys {
    final access = _access;
    if (access == null) return const {};
    return {
      for (final grant in access.grants)
        if (target.isLocked(grant) ||
            (!isAdmin &&
                grant.userId != null &&
                grant.name == selfUsername &&
                grant.from == access.relPath &&
                grant.level == AccessLevel.owner.name))
          principalFor(grant).keySuffix,
    };
  }

  /// The level set on the item itself for [principal], or null when its
  /// access, if any, is only inherited.
  AccessLevel? directLevel(PrincipalItem principal) {
    for (final grant in grants) {
      if (!grant.isInherited &&
          grant.principal.kind == principal.kind &&
          grant.principal.id == principal.id) {
        return grant.level;
      }
    }
    return null;
  }

  /// The set a chat channel's own row gives [principal], or null when it has
  /// no row.
  Set<ChatPermission>? directPermissions(PrincipalItem principal) {
    for (final grant in grants) {
      if (grant.principal.kind == principal.kind &&
          grant.principal.id == principal.id) {
        return grant.permissions;
      }
    }
    return null;
  }

  /// Whether giving [principal] [permissions], or removing its row when
  /// [permissions] is null, takes `read_messages` away from a row that had
  /// it, which rotates the channel key (#2417). The sheet warns first.
  bool losesKey(PrincipalItem principal, Set<ChatPermission>? permissions) =>
      (directPermissions(principal)?.contains(ChatPermission.readMessages) ??
          false) &&
      !(permissions?.contains(ChatPermission.readMessages) ?? false);

  /// Whether giving [principal] [level], or removing its access when [level]
  /// is null, takes away ownership set on the item. The sheet asks before any
  /// such change, whichever control makes it.
  bool losesOwnership(PrincipalItem principal, AccessLevel? level) =>
      directLevel(principal) == AccessLevel.owner && level != AccessLevel.owner;

  /// The package's view of who [grant] is for.
  static PrincipalItem principalFor(PathGrant grant) {
    final groupId = grant.groupId;
    return groupId != null
        ? PrincipalItem(
            kind: PrincipalKind.group,
            id: groupId,
            name: grant.name,
            isBuiltin: grant.builtin,
          )
        : PrincipalItem(
            kind: PrincipalKind.user,
            id: grant.userId ?? 0,
            name: grant.name,
          );
  }

  /// The level the Quark calls [level]. An unknown one reads as view only.
  static AccessLevel levelFor(String level) {
    for (final value in AccessLevel.values) {
      if (value.name == level) return value;
    }
    return AccessLevel.read;
  }

  /// What a "From" line calls the folder at [path]: its own name, or `/` for
  /// the top of the device, as the file browser's breadcrumb does.
  static String folderName(String path) {
    final segments = [
      for (final segment in path.split('/'))
        if (segment.isNotEmpty) segment,
    ];
    return segments.isEmpty ? '/' : segments.last;
  }

  /// Fetches the access and who the item can be shared with. A newer load, or
  /// a change the Quark answers, supersedes this one.
  Future<void> load() async {
    final generation = ++_generation;
    notifyListeners();
    try {
      final results = await Future.wait<Object>([
        target.load(),
        _loadPrincipals(),
      ]);
      if (!_isCurrent(generation)) return;
      _access = results[0] as PathAccess;
      _principals = results[1] as SharePrincipals;
      _error = null;
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _error = error;
    } finally {
      if (_isCurrent(generation)) {
        notifyListeners();
      }
    }
  }

  /// Gives [principal] [level] access to the item, or changes the level it
  /// has. Null on success, otherwise the failure.
  Future<Object?> share(PrincipalItem principal, AccessLevel level) => _change(
    principal,
    () => target.grant(
      userId: _userId(principal),
      groupId: _groupId(principal),
      level: level.name,
    ),
  );

  /// Gives [principal] the set [permissions] on a chat channel, or replaces
  /// the set its row has. Null on success, otherwise the failure.
  Future<Object?> sharePermissions(
    PrincipalItem principal,
    Set<ChatPermission> permissions,
  ) => _change(
    principal,
    () => target.grantPermissions(
      userId: _userId(principal),
      groupId: _groupId(principal),
      permissions: permissions,
    ),
  );

  /// Removes the access set on the item for [principal]. Null on success,
  /// otherwise the failure.
  Future<Object?> revoke(PrincipalItem principal) => _change(
    principal,
    () =>
        target.revoke(userId: _userId(principal), groupId: _groupId(principal)),
  );

  static int? _userId(PrincipalItem principal) =>
      principal.kind == PrincipalKind.user ? principal.id : null;

  static int? _groupId(PrincipalItem principal) =>
      principal.kind == PrincipalKind.group ? principal.id : null;

  /// Runs [request] for [principal], one change per principal at a time, and
  /// takes the Quark's answer as the new state.
  Future<Object?> _change(
    PrincipalItem principal,
    Future<PathAccess> Function() request,
  ) async {
    final key = principal.keySuffix;
    if (_busy.contains(key)) return null;
    _busy.add(key);
    notifyListeners();
    try {
      final access = await request();
      if (!isDisposed) {
        // The answer is the whole list, newer than any load still out.
        _generation++;
        _access = access;
        _error = null;
      }
      return null;
    } catch (error) {
      return error;
    } finally {
      _busy.remove(key);
      notifyListeners();
    }
  }

  bool _isCurrent(int generation) => !isDisposed && generation == _generation;
}
