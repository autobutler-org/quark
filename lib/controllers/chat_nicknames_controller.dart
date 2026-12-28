import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_names_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Everyone's chat nickname (#5386), kept in memory for whatever names a
/// person in chat.
///
/// Once refreshed, it refreshes again on `chat_nicknames_changed`, on `resync`,
/// which a reconnect sends too, and when the account or the active Quark
/// changes. Nicknames belong to one Quark: [nicknames] is empty the moment
/// another is active or nobody is signed in, and an answer that arrives after a
/// switch is dropped. A failed refresh keeps what there was.
class ChatNicknamesController extends ChangeNotifier with SafeNotifier {
  /// Builds a controller. Every collaborator has a real default; tests pass
  /// fakes. [scope] names the Quark in use, null while signed out, and
  /// [accountChanges] fires when it may have changed.
  ChatNicknamesController({
    Future<List<({int userId, String username, String nickname})>?> Function()
        list =
        ChatNamesService.listNicknames,
    Future<void> Function(String nickname) set = ChatNamesService.setNickname,
    Future<void> Function(int userId) clear = ChatNamesService.clearNickname,
    int? Function() userId = _appUserId,
    String? Function() scope = _currentScope,
    Listenable? accountChanges,
    Stream<FileEvent>? events,
  }) : _list = list,
       _set = set,
       _clear = clear,
       _userId = userId,
       _currentQuark = scope,
       _accountChanges =
           accountChanges ??
           Listenable.merge([
             AppSettings.instance.sessionTokenNotifier,
             AppSettings.instance.activeHostNotifier,
           ]),
       _eventStream = events;

  /// The one the app uses.
  static final ChatNicknamesController instance = ChatNicknamesController();

  /// The most characters the Quark takes in a nickname.
  static const int maxLength = 32;

  static int? _appUserId() => AppSettings.instance.userId.value;

  // The Quark's identity, not the address it is reached at.
  static String? _currentScope() => AppSettings.instance.sessionToken == null
      ? null
      : AppSettings.instance.activeHost ?? apiBaseUrl;

  final Future<List<({int userId, String username, String nickname})>?>
  Function()
  _list;
  final Future<void> Function(String nickname) _set;
  final Future<void> Function(int userId) _clear;
  final int? Function() _userId;
  final String? Function() _currentQuark;
  final Listenable _accountChanges;
  final Stream<FileEvent>? _eventStream;
  StreamSubscription<FileEvent>? _events;

  /// The Quark [_nicknames] came from.
  String? _quark;

  /// Null until the Quark answers, and from one without the route.
  ChatNicknames? _nicknames;

  Future<void>? _refreshing;
  bool _stale = false;

  /// Everyone's nickname on the Quark in use, as far as this device knows.
  ChatNicknames get nicknames => (isSupported ? _nicknames : null) ?? .none;

  /// Whether the Quark in use answered with its nicknames, so one can be set.
  bool get isSupported =>
      _nicknames != null && _quark != null && _quark == _currentQuark();

  /// The signed-in account's own nickname, or null when it has none.
  String? get mine => nicknames.of(_userId());

  /// [nicknames], once the Quark has been asked for them. Never throws.
  Future<ChatNicknames> load() async {
    if (!isSupported) await refresh();
    return nicknames;
  }

  /// Reads the nicknames from the Quark. Never throws. A call while one is
  /// running makes it start over, so no change is missed.
  Future<void> refresh() {
    if (_events == null) {
      _events = (_eventStream ?? EventsService.instance.events).listen((event) {
        if (event.kind == 'chat_nicknames_changed' || event.kind == 'resync') {
          unawaited(refresh());
        }
      });
      _accountChanges.addListener(_onAccountChanged);
    }
    _stale = true;
    return _refreshing ??= _refreshWhileStale().whenComplete(
      () => _refreshing = null,
    );
  }

  /// Sets the signed-in account's nickname, blank for none, and throws what
  /// the Quark refused it with.
  Future<void> setMine(String nickname) async {
    await _set(nickname);
    await refresh();
  }

  /// Clears account [userId]'s nickname, and throws what the Quark refused it
  /// with.
  Future<void> clear(int userId) async {
    await _clear(userId);
    await refresh();
  }

  /// Stops following the Quark and the account until the next [refresh].
  void stop() {
    if (_events != null) _accountChanges.removeListener(_onAccountChanged);
    unawaited(_events?.cancel());
    _events = null;
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }

  void _onAccountChanged() => unawaited(refresh());

  Future<void> _refreshWhileStale() async {
    while (_stale && !isDisposed) {
      _stale = false;
      final quark = _currentQuark();
      if (quark != _quark) {
        _quark = quark;
        _nicknames = null;
        notifyListeners();
      }
      if (quark == null) continue;
      try {
        final listed = await _list();
        if (quark != _currentQuark()) continue;
        _nicknames = listed == null ? null : ChatNicknames(listed);
        notifyListeners();
      } catch (e) {
        debugPrint('chat: nicknames not loaded: $e');
      }
    }
  }
}
