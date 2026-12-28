import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show ImageProvider, MemoryImage;
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_emoji_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The household's own emoji (#5366), kept in memory for chat to draw from.
///
/// [refresh] downloads the whole set, and after it only what is new or has
/// changed. Nothing else ever asks the Quark for a picture: a request made
/// because a message, the picker or a suggestion shows an emoji would tell the
/// Quark which one an encrypted message holds. So a name [emoji] lacks stays
/// text until the next refresh.
///
/// Once refreshed, it refreshes again on `chat_emoji_changed`, on `resync`,
/// which a reconnect sends too, and when the account or the active Quark
/// changes. The set belongs to one Quark: [emoji] is empty the moment another
/// is active or nobody is signed in, and an answer that arrives after a switch
/// is dropped.
///
/// A Quark without the routes has no emoji and [isSupported] is false, which
/// is no error. A failed refresh keeps what there was, and a picture that
/// fails is left out until the next one.
class ChatEmojiController extends ChangeNotifier with SafeNotifier {
  /// Builds a controller. Every collaborator has a real default; tests pass
  /// fakes. [scope] names the Quark in use, null while signed out, and
  /// [accountChanges] fires when it may have changed.
  ChatEmojiController({
    Future<Map<String, int>?> Function() list = ChatEmojiService.list,
    Future<Uint8List> Function(String name, int version) read =
        ChatEmojiService.read,
    Future<void> Function(
          String name, {
          required Uint8List bytes,
          required String filename,
        })
        add =
        ChatEmojiService.add,
    Future<void> Function(String name) remove = ChatEmojiService.remove,
    String? Function() scope = _currentScope,
    Listenable? accountChanges,
    Stream<FileEvent>? events,
  }) : _list = list,
       _read = read,
       _add = add,
       _remove = remove,
       _currentQuark = scope,
       _accountChanges =
           accountChanges ??
           Listenable.merge([
             AppSettings.instance.sessionTokenNotifier,
             AppSettings.instance.activeHostNotifier,
           ]),
       _eventStream = events;

  /// The one the app uses.
  static final ChatEmojiController instance = ChatEmojiController();

  // The Quark's identity, not the address it is reached at, so leaving home
  // does not download the set again.
  static String? _currentScope() => AppSettings.instance.sessionToken == null
      ? null
      : AppSettings.instance.activeHost ?? apiBaseUrl;

  final Future<Map<String, int>?> Function() _list;
  final Future<Uint8List> Function(String name, int version) _read;
  final Future<void> Function(
    String name, {
    required Uint8List bytes,
    required String filename,
  })
  _add;
  final Future<void> Function(String name) _remove;
  final String? Function() _currentQuark;
  final Listenable _accountChanges;
  final Stream<FileEvent>? _eventStream;
  StreamSubscription<FileEvent>? _events;

  /// The Quark everything below came from.
  String? _quark;

  /// Every emoji the Quark listed, with its version; null until it answers,
  /// and from a Quark without the routes.
  Map<String, int>? _listed;

  /// The pictures downloaded, with the version of each.
  Map<String, ({int version, ImageProvider image})> _pictures = const {};
  Map<String, ImageProvider> _emoji = const {};

  Future<void>? _refreshing;
  bool _stale = false;

  bool get _isCurrent => _quark != null && _quark == _currentQuark();

  /// The picture of each emoji on this device, by name, in name order.
  Map<String, ImageProvider> get emoji => _isCurrent ? _emoji : const {};

  /// Whether the Quark in use has household emoji, so one can be added.
  bool get isSupported => _isCurrent && _listed != null;

  /// Whether the household already has an emoji called [name], its picture
  /// downloaded or not.
  bool isTaken(String name) =>
      _isCurrent && (_listed?.containsKey(name) ?? false);

  /// Brings the set up to date with the Quark. Never throws. A call while one
  /// is running makes it start over, so no change is missed.
  Future<void> refresh() {
    if (_events == null) {
      _events = (_eventStream ?? EventsService.instance.events).listen((event) {
        if (event.kind == 'chat_emoji_changed' || event.kind == 'resync') {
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

  /// Adds the image [bytes], picked as [filename], as emoji [name], and throws
  /// what the Quark refused it with.
  Future<void> add(
    String name, {
    required Uint8List bytes,
    required String filename,
  }) async {
    await _add(name, bytes: bytes, filename: filename);
    await refresh();
  }

  /// Removes emoji [name], and throws what the Quark refused it with.
  Future<void> remove(String name) async {
    final quark = _currentQuark();
    await _remove(name);
    if (quark == _quark) {
      _keep({...?_listed}..remove(name), {..._pictures}..remove(name));
    }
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
        _keep(null, const {});
      }
      if (quark == null) continue;
      try {
        await _download(quark);
      } catch (e) {
        debugPrint('chat: household emoji not loaded: $e');
      }
    }
  }

  /// Downloads what [quark] has that this device lacks, a few at a time and in
  /// the order listed, and stops once another Quark is in use.
  Future<void> _download(String quark) async {
    final listed = await _list();
    if (quark != _currentQuark()) return;
    final pictures = {
      for (final MapEntry(key: name, value: version) in (listed ?? {}).entries)
        if (_pictures[name] case final had? when had.version == version)
          name: had,
    };
    final missing = [
      for (final name in (listed ?? {}).keys)
        if (!pictures.containsKey(name)) name,
    ].iterator;
    Future<void> work() async {
      while (quark == _currentQuark() && !isDisposed && missing.moveNext()) {
        final name = missing.current;
        final version = listed![name]!;
        try {
          final bytes = await _read(name, version);
          pictures[name] = (version: version, image: MemoryImage(bytes));
        } catch (_) {
          // Left out, and tried again on the next refresh.
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < ChatConfig.emojiDownloads; i++) work(),
    ]);
    if (quark == _currentQuark()) _keep(listed, pictures);
  }

  void _keep(
    Map<String, int>? listed,
    Map<String, ({int version, ImageProvider image})> pictures,
  ) {
    _listed = listed;
    _pictures = pictures;
    _emoji = Map.unmodifiable({
      for (final name in (listed ?? {}).keys)
        if (pictures[name] case final picture?) name: picture.image,
    });
    notifyListeners();
  }
}
