import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/user_account.dart';
import 'package:quark/services/chat_channels_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/services/users_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ListUsersFn = Future<List<UserAccount>> Function();
typedef AccountActionFn = Future<void> Function(String username);
typedef ApproveRequestFn =
    Future<void> Function(
      String username, {
      List<String>? apps,
      String? landingApp,
    });
typedef SetUserAppsFn =
    Future<List<String>> Function(
      String username,
      List<String> apps, {
      bool updateLandingApp,
      String? landingApp,
    });
typedef DeleteUserFn = Future<int> Function(String username);
typedef ReadAccessRequestsFn = Future<bool> Function();
typedef SetAccessRequestsFn = Future<bool> Function(bool enabled);
typedef OpenDirectMessageFn =
    Future<ChatChannel> Function(List<int> userIds, {int? fromChannelId});
typedef CreateUserFn =
    Future<UserAccount> Function({
      required String username,
      required String password,
      List<String>? apps,
      String? landingApp,
    });

/// State behind Quark admin › People (#1662, #4152): the accounts and pending requests on
/// the Quark, whether it takes requests, creating an account, and the admin
/// actions on one account at a time.
///
/// Service calls arrive as function parameters defaulting to [UsersService],
/// so a test passes fakes without a mocking library. Actions hand back the
/// raw failure rather than copy; the page turns it into a sentence with
/// `Errors`.
class UsersController extends ChangeNotifier with SafeNotifier {
  UsersController({
    this.selfUsername,
    ListUsersFn listUsers = UsersService.list,
    AccountActionFn promoteUser = UsersService.promote,
    AccountActionFn demoteUser = UsersService.demote,
    ApproveRequestFn approveRequest = UsersService.approve,
    SetUserAppsFn setUserApps = UsersService.setApps,
    AccountActionFn denyRequest = UsersService.deny,
    AccountActionFn disableUser = UsersService.disable,
    AccountActionFn enableUser = UsersService.enable,
    DeleteUserFn deleteUser = UsersService.delete,
    ReadAccessRequestsFn readAccessRequests =
        UsersService.accessRequestsEnabled,
    SetAccessRequestsFn setAccessRequests =
        UsersService.setAccessRequestsEnabled,
    Future<bool> Function() readSharedScreens =
        SettingsService.getSharedScreens,
    Future<bool> Function(bool enabled) setSharedScreens =
        SettingsService.setSharedScreens,
    CreateUserFn createUser = UsersService.create,
    OpenDirectMessageFn openDirectMessage =
        ChatChannelsService.openDirectMessage,
  }) : _listUsers = listUsers,
       _promoteUser = promoteUser,
       _demoteUser = demoteUser,
       _approveRequest = approveRequest,
       _setUserApps = setUserApps,
       _denyRequest = denyRequest,
       _disableUser = disableUser,
       _enableUser = enableUser,
       _deleteUser = deleteUser,
       _readAccessRequests = readAccessRequests,
       _setAccessRequests = setAccessRequests,
       _readSharedScreens = readSharedScreens,
       _setSharedScreens = setSharedScreens,
       _createUser = createUser,
       _openDirectMessage = openDirectMessage;

  /// The signed-in account, whose row offers only changing granted apps.
  final String? selfUsername;

  final ListUsersFn _listUsers;
  final AccountActionFn _promoteUser;
  final AccountActionFn _demoteUser;
  final ApproveRequestFn _approveRequest;
  final SetUserAppsFn _setUserApps;
  final AccountActionFn _denyRequest;
  final AccountActionFn _disableUser;
  final AccountActionFn _enableUser;
  final DeleteUserFn _deleteUser;
  final ReadAccessRequestsFn _readAccessRequests;
  final SetAccessRequestsFn _setAccessRequests;
  final Future<bool> Function() _readSharedScreens;
  final Future<bool> Function(bool enabled) _setSharedScreens;
  final CreateUserFn _createUser;
  final OpenDirectMessageFn _openDirectMessage;

  List<UserAccount> _users = const [];
  bool? _accessRequestsEnabled;
  bool _isSavingAccessRequests = false;
  bool? _sharedScreensEnabled;
  bool _isSavingSharedScreens = false;
  bool _isCreating = false;
  Object? _createError;
  bool _hasLoaded = false;
  Object? _error;
  final Set<String> _busy = {};

  /// Bumped by every load, so a slow response cannot overwrite a newer one.
  int _generation = 0;

  /// Every account that is not a pending request, for the accounts list.
  List<UserAccountItem> get accounts => [
    for (final user in _users)
      if (user.status != UserAccount.pending) itemFor(user),
  ];

  /// Requests waiting for an admin.
  List<UserAccountItem> get pending => [
    for (final user in _users)
      if (user.status == UserAccount.pending) itemFor(user),
  ];

  /// Every account that can sign in, for picking who joins a group (#1910).
  /// Pending and turned-off accounts are left out: the Quark refuses to add
  /// them.
  List<PrincipalItem> get activeAccounts => [
    for (final user in _users)
      if (user.status == UserAccount.active)
        PrincipalItem(
          kind: PrincipalKind.user,
          id: user.id,
          name: user.username,
        ),
  ];

  /// Whether the Quark takes account requests. Null until the first load.
  bool? get accessRequestsEnabled => _accessRequestsEnabled;

  /// Whether a change to [accessRequestsEnabled] is being saved.
  bool get isSavingAccessRequests => _isSavingAccessRequests;

  /// Whether several people may use one photo frame (#3438). Null until the
  /// first load, and while it cannot be read, so the page leaves the switch
  /// out rather than guess.
  bool? get sharedScreensEnabled => _sharedScreensEnabled;

  /// Whether a change to [sharedScreensEnabled] is being saved.
  bool get isSavingSharedScreens => _isSavingSharedScreens;

  /// Whether an account is being created.
  bool get isCreating => _isCreating;

  /// Why the last create was refused, or null. Raw; the page composes the
  /// copy, and the open dialog shows it.
  Object? get createError => _createError;

  /// Whether any load has succeeded, so a refresh keeps the rows showing.
  bool get hasLoaded => _hasLoaded;

  /// Why the last load failed, or null. Raw; the page composes the copy.
  Object? get error => _error;

  /// Accounts with an action in flight.
  Set<String> get busyUsernames => Set.unmodifiable(_busy);

  /// The package's view of [user].
  static UserAccountItem itemFor(UserAccount user) => UserAccountItem(
    username: user.username,
    isAdmin: user.isAdmin,
    status: switch (user.status) {
      UserAccount.pending => UserAccountStatus.pending,
      UserAccount.disabled => UserAccountStatus.disabled,
      _ => UserAccountStatus.active,
    },
    shortRecoveryPhrase: user.shortRecoveryPhrase,
    apps: GrantableApp.fromIds(user.apps),
    landingApp: user.landingApp == null
        ? null
        : GrantableApp.byId(user.landingApp!),
  );

  /// The granted apps currently known for [username], or null if not loaded.
  Set<GrantableApp>? appsFor(String username) {
    for (final user in _users) {
      if (user.username == username) return GrantableApp.fromIds(user.apps);
    }
    return null;
  }

  /// The landing app currently known for [username], or null if unset/automatic
  /// or not loaded (#4120).
  GrantableApp? landingAppFor(String username) {
    for (final user in _users) {
      if (user.username == username) {
        final raw = user.landingApp;
        return raw == null ? null : GrantableApp.byId(raw);
      }
    }
    return null;
  }

  /// Fetches the accounts, the access-requests setting and the shared frame
  /// setting. A newer load supersedes this one. The shared frame setting
  /// failing to load hides its switch but not the accounts.
  Future<void> load() async {
    final generation = ++_generation;
    notifyListeners();
    try {
      final results = await Future.wait<Object?>([
        _listUsers(),
        _readAccessRequests(),
        _readSharedScreens().then<bool?>((on) => on, onError: (_) => null),
      ]);
      if (!_isCurrent(generation)) return;
      _users = results[0] as List<UserAccount>;
      _accessRequestsEnabled = results[1] as bool;
      _sharedScreensEnabled = results[2] as bool?;
      _error = null;
      _hasLoaded = true;
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _error = error;
    } finally {
      if (_isCurrent(generation)) {
        notifyListeners();
      }
    }
  }

  /// Makes [username] an admin. Null on success, otherwise the failure.
  Future<Object?> promote(String username) =>
      _act(username, () => _promoteUser(username));

  /// Stops [username] being an admin. Null on success, otherwise the failure.
  Future<Object?> demote(String username) =>
      _act(username, () => _demoteUser(username));

  /// Approves the request from [username] with optional [apps] and
  /// [landingApp]. Null on success, otherwise the failure.
  Future<Object?> approve(
    String username, {
    Set<GrantableApp>? apps,
    GrantableApp? landingApp,
  }) => _act(
    username,
    () => _approveRequest(
      username,
      apps: apps == null ? null : GrantableApp.toIds(apps),
      landingApp: landingApp?.id,
    ),
  );

  /// Replaces [username]'s granted [apps] (#4118), and when [updateLandingApp]
  /// is true updates or clears its landing app (#4120). Null on success,
  /// otherwise the failure.
  Future<Object?> setApps(
    String username,
    Set<GrantableApp> apps, {
    bool updateLandingApp = false,
    GrantableApp? landingApp,
  }) => _act(username, () async {
    await _setUserApps(
      username,
      GrantableApp.toIds(apps),
      updateLandingApp: updateLandingApp,
      landingApp: landingApp?.id,
    );
  });

  /// Denies the request from [username]. Null on success, otherwise the
  /// failure.
  Future<Object?> deny(String username) =>
      _act(username, () => _denyRequest(username));

  /// Turns [username] off (#1909). Null on success, otherwise the failure.
  Future<Object?> disable(String username) =>
      _act(username, () => _disableUser(username));

  /// Turns [username] back on. Null on success, otherwise the failure.
  Future<Object?> enable(String username) =>
      _act(username, () => _enableUser(username));

  /// Deletes [username]; the files they owned stay and become the signed-in
  /// admin's. Null on success, otherwise the failure.
  Future<Object?> delete(String username) =>
      _act(username, () => _deleteUser(username));

  /// Opens the signed-in account's direct message with [username] in chat
  /// (#2423), made the first time, and returns its channel id for the page
  /// to go to. Throws the failure, for the page to put into words.
  Future<int> message(String username) async {
    final user = _users.firstWhere((u) => u.username == username);
    final channel = await _openDirectMessage([user.id]);
    return channel.id;
  }

  /// Creates the account [input] describes (#1873). True when it was created
  /// and the list reloaded; false when [createError] now says why not.
  /// Ignored while another create is in flight.
  Future<bool> create(CreateUserInput input) async {
    if (_isCreating) return false;
    _isCreating = true;
    _createError = null;
    notifyListeners();
    try {
      await _createUser(
        username: input.username,
        password: input.password,
        apps: GrantableApp.toIds(input.apps),
        landingApp: input.landingApp?.id,
      );
      await load();
      return true;
    } catch (error) {
      if (!isDisposed) _createError = error;
      return false;
    } finally {
      _isCreating = false;
      notifyListeners();
    }
  }

  /// Forgets the last create refusal, for a dialog opened fresh.
  void clearCreateError() {
    if (_createError == null) return;
    _createError = null;
    notifyListeners();
  }

  /// Turns account requests on or off. Null on success, otherwise the
  /// failure, in which case the setting is left as it was.
  Future<Object?> setAccessRequestsEnabled(bool enabled) async {
    if (_isSavingAccessRequests) return null;
    _isSavingAccessRequests = true;
    notifyListeners();
    try {
      final saved = await _setAccessRequests(enabled);
      if (!isDisposed) _accessRequestsEnabled = saved;
      return null;
    } catch (error) {
      return error;
    } finally {
      _isSavingAccessRequests = false;
      notifyListeners();
    }
  }

  /// Lets several people use one photo frame, or not (#3438). Null on
  /// success, otherwise the failure, in which case the setting is left as it
  /// was.
  Future<Object?> setSharedScreensEnabled(bool enabled) async {
    if (_isSavingSharedScreens) return null;
    _isSavingSharedScreens = true;
    notifyListeners();
    try {
      final saved = await _setSharedScreens(enabled);
      if (!isDisposed) _sharedScreensEnabled = saved;
      return null;
    } catch (error) {
      return error;
    } finally {
      _isSavingSharedScreens = false;
      notifyListeners();
    }
  }

  /// Runs [request] for [username], one action per account at a time, and
  /// reloads when it worked.
  Future<Object?> _act(String username, Future<void> Function() request) async {
    if (_busy.contains(username)) return null;
    _busy.add(username);
    notifyListeners();
    try {
      await request();
      await load();
      return null;
    } catch (error) {
      return error;
    } finally {
      _busy.remove(username);
      notifyListeners();
    }
  }

  bool _isCurrent(int generation) => !isDisposed && generation == _generation;
}
