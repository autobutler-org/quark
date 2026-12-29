import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:quark/controllers/chat_mention_finder.dart';
import 'package:quark/controllers/chat_nicknames_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/followed_calendars_controller.dart'
    show LoadMySettingsFn, UpdateMySettingsFn;
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/models/chat_alert_choices.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/router.dart' show AppRoutes;
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_alerts_prefs.dart';
import 'package:quark/services/chat_channels_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The phone's own alerts for new chat messages, for the whole app session
/// (#2427).
///
/// It listens to the events socket the app already holds open, so it alerts
/// only while the app is running. A closed app's alerts come from a push on
/// iOS (`PushNotificationsController`), and on Android from the periodic check
/// (`BackgroundNotificationsController`) or, when opted in, the service that
/// keeps the socket open (`InstantChatServiceController`). An alert names the
/// channel, or the people in a direct message, and never the message, which
/// stays encrypted. Only for a channel at [ChatAlertLevel.mentions] is a
/// message opened, on this device, to see whether it mentions the account
/// (#5629).
///
/// A `chat_message_created` event alerts unless
///
/// - the account wrote it, under its pseudonym in an anonymous channel;
/// - its channel is on screen, or the account has read past it elsewhere;
/// - [ChatAlertChoices.reasonToAlert] finds no reason: its channel is muted,
///   Do Not Disturb is on, or the channel alerts on mentions only and the
///   message has none, or can't be opened;
/// - it is a reply in a side conversation the account is not involved in,
///   which the channel's unread count leaves out too (#4349).
///
/// Messages missed while the socket was down raise none: the unread counts
/// cover those. Neither does an edit, even one that adds a mention.
///
/// Levels and Do Not Disturb are in the account's own settings, so they hold
/// on every phone it is signed in on. They are read again for each message,
/// since a change made on another device sends no event, and when they can't
/// be read there is no alert rather than one the person had turned off.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class ChatAlertsController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  ChatAlertsController({
    bool Function()? isSupported,
    LocalAlertsPermissionController? permission,
    LoadMySettingsFn loadMySettings = SettingsService.getMySettings,
    UpdateMySettingsFn updateMySettings = SettingsService.updateMySettings,
    Future<List<ChatChannel>> Function() listChannels =
        ChatChannelsService.listChannels,
    Future<void> Function(LocalAlert alert) showAlert = LocalAlerts.showChat,
    Future<bool> Function()? areAllowed,
    Future<bool> Function()? askPermission,
    Future<bool> Function() loadAsked = ChatAlertsPrefs.asked,
    Future<void> Function() saveAsked = ChatAlertsPrefs.setAsked,
    Future<ChatNicknames> Function() loadNicknames = _appNicknames,
    ChatMentionFinder? mentions,
    ChatUnreadController? unread,
    Stream<FileEvent> Function() events = _appEvents,
    ValueListenable<String?> Function() session = _appSession,
    int? Function() userId = _appUserId,
    DateTime Function() clock = DateTime.now,
  }) : _permission =
           permission ??
           (areAllowed == null && askPermission == null && isSupported == null
               ? LocalAlertsPermissionController.instance
               : null),
       _isSupported = isSupported ?? (() => LocalAlerts.isSupported),
       _loadMySettings = loadMySettings,
       _updateMySettings = updateMySettings,
       _listChannels = listChannels,
       _showAlert = showAlert,
       _areAllowed = areAllowed ?? LocalAlerts.areAllowed,
       _askPermission = askPermission ?? LocalAlerts.requestPermission,
       _loadAsked = loadAsked,
       _saveAsked = saveAsked,
       _loadNicknames = loadNicknames,
       _mentions = mentions ?? ChatMentionFinder(),
       _unread = unread ?? ChatUnreadController.instance,
       _events = events,
       _session = session,
       _userId = userId,
       _clock = clock;

  /// The app's one controller.
  static final ChatAlertsController instance = ChatAlertsController();

  /// The first alert id chat uses, above the calendar's and the morning
  /// summary's. Each channel has one, so its newest message replaces the
  /// alert for the one before.
  static const int idBase = 1100000000;

  /// How many ids chat uses, which keeps them within Android's 32 bits.
  static const int _idCount = 1000000000;

  final LocalAlertsPermissionController? _permission;
  final bool Function() _isSupported;
  final LoadMySettingsFn _loadMySettings;
  final UpdateMySettingsFn _updateMySettings;
  final Future<List<ChatChannel>> Function() _listChannels;
  final Future<void> Function(LocalAlert alert) _showAlert;
  final Future<bool> Function() _areAllowed;
  final Future<bool> Function() _askPermission;
  final Future<bool> Function() _loadAsked;
  final Future<void> Function() _saveAsked;
  final Future<ChatNicknames> Function() _loadNicknames;
  final ChatMentionFinder _mentions;
  final ChatUnreadController _unread;
  final Stream<FileEvent> Function() _events;
  final ValueListenable<String?> Function() _session;
  final int? Function() _userId;
  final DateTime Function() _clock;

  StreamSubscription<FileEvent>? _subscription;
  ValueListenable<String?>? _sessionToken;
  AppLifecycleListener? _lifecycle;
  bool _accountStarted = false;
  bool _phoneAlertsStarted = false;
  bool _permissionKnown = false;
  bool _allowed = false;
  bool _asked = false;
  bool _refused = false;
  ChatAlertChoices _choices = const ChatAlertChoices();
  bool _hasLoaded = false;
  bool _isSaving = false;
  String? _error;

  /// Whether this device alerts at all: iOS, Android and macOS.
  bool get isSupported => _permission?.isSupported ?? _isSupported();

  /// Whether the phone lets the app show alerts.
  bool get isAllowed => _permission?.isAllowed ?? _allowed;

  /// Whether the phone refused to let the app show alerts when it was last
  /// asked, so only its own settings can allow them. Persists across restarts
  /// through [LocalAlertsPermissionController].
  bool get isBlocked =>
      _permission != null ? _permission.isBlocked : (_refused && !_allowed);

  /// Whether opening Chat should ask the person about alerts: this phone
  /// does not allow them yet, and the app has not asked about chat's.
  bool get shouldAsk =>
      isSupported &&
      _permissionKnown &&
      _signedIn &&
      !isAllowed &&
      !_asked &&
      !(_permission?.hasAsked ?? false);

  /// Whether the account stopped every chat alert.
  bool get doNotDisturb => _choices.doNotDisturb;

  /// Whether alerts leave out the names of channels and people (#5846).
  bool get hideNames => _choices.hideNames;

  /// Whether the account muted channel [channelId]'s alerts.
  bool isMuted(int channelId) => levelOf(channelId) == ChatAlertLevel.muted;

  /// Which of channel [channelId]'s messages alert the account.
  ChatAlertLevel levelOf(int channelId) => _choices.levelOf(channelId);

  /// Whether the account's choices have been read.
  bool get hasLoaded => _hasLoaded;

  /// Whether a choice is saving.
  bool get isSaving => _isSaving;

  /// The last failure to load or save Do Not Disturb, worded for the user,
  /// or null.
  String? get error => _error;

  bool get _signedIn => _sessionToken?.value != null;

  /// Tracks the signed-in account's chat alert preferences on every platform
  /// (so Do Not Disturb and mutes stay in sync on web and desktop too), and
  /// starts phone alert delivery on iOS, Android and macOS. Safe to call more than
  /// once.
  Future<void> start() async {
    if (!_accountStarted) {
      _accountStarted = true;
      _sessionToken = _session()..addListener(_onSessionChanged);
    }
    if (isSupported && !_phoneAlertsStarted) {
      _phoneAlertsStarted = true;
      _subscription = _events().listen((event) => unawaited(_onEvent(event)));
      _lifecycle = AppLifecycleListener(onResume: _onResume);
      _permission?.addListener(_onPermissionChanged);
      try {
        _asked = await _loadAsked();
        if (_permission != null) {
          await _permission.start();
          _allowed = _permission.isAllowed;
        } else {
          _allowed = await _areAllowed();
        }
        _permissionKnown = true;
      } catch (e) {
        debugPrint('[chat_alerts_controller.dart] Failed to read state: $e');
      }
      notifyListeners();
    }
    if (_signedIn) await load();
  }

  void _onPermissionChanged() {
    final permission = _permission;
    if (permission == null) return;
    _allowed = permission.isAllowed;
    _permissionKnown = permission.hasLoaded;
    notifyListeners();
  }

  /// Reads the account's choices.
  Future<void> load() async {
    final token = _sessionToken?.value;
    try {
      final settings = await _loadMySettings();
      if (token != _sessionToken?.value) return;
      _take(settings);
      _error = null;
    } catch (e) {
      if (token != _sessionToken?.value) return;
      _error = Errors.message(e, 'load your settings');
    }
    notifyListeners();
  }

  void _take(Map<String, dynamic> settings) {
    _choices = ChatAlertChoices.fromSettings(settings);
    _hasLoaded = true;
  }

  /// Back in the foreground the person may have changed the phone's
  /// notification setting, or the account's choices on another device.
  Future<void> _onResume() async {
    try {
      _allowed = _permission != null
          ? await _permission.refresh()
          : await _areAllowed();
      notifyListeners();
    } catch (e) {
      debugPrint('[chat_alerts_controller.dart] Failed to read: $e');
    }
    if (_signedIn) await load();
  }

  /// Another account, or none: its choices are not this one's.
  void _onSessionChanged() {
    _choices = const ChatAlertChoices();
    _hasLoaded = false;
    _error = null;
    notifyListeners();
    if (_signedIn) unawaited(load());
  }

  // ponytail: every message that may alert reads the account's settings and
  // the channel list. Publish a settings event and keep both here if a busy
  // Quark makes that heavy.
  Future<void> _onEvent(FileEvent event) async {
    final data = event.data;
    if (event.kind != 'chat_message_created' || data is! Map) return;
    final channelId = (data['channelId'] as num?)?.toInt();
    if (channelId == null || !_signedIn || !isAllowed) return;
    if (_unread.isViewing(channelId)) return;
    final message = data['message'];
    final messageId =
        (data['messageId'] as num?)?.toInt() ??
        (message is Map ? (message['id'] as num?)?.toInt() : null);
    final authorId = message is Map
        ? (message['authorId'] as num?)?.toInt()
        : null;
    final isReply = data['rootId'] != null;
    final branchesBefore = _unread.splits[channelId]?.branches ?? 0;
    final token = _sessionToken?.value;
    try {
      final (settings, channels) = await (
        _loadMySettings(),
        _listChannels(),
      ).wait;
      if (isDisposed || token != _sessionToken?.value) return;
      _take(settings);
      notifyListeners();
      final channel = channels.where((c) => c.id == channelId).firstOrNull;
      if (channel == null) return;
      final me = channel.anonymous ? channel.selfId ?? _userId() : _userId();
      if (authorId == me || _unread.isViewing(channelId)) return;
      final unread = isReply
          ? channel.branchUnreadCount > branchesBefore
          : messageId == null || messageId > channel.lastReadMessageId;
      if (!unread) return;
      final reason = await _choices.reasonToAlert(
        channel,
        mentionsMe: () => _mentions.inEvent(channel, message, _userId()),
      );
      if (reason == null) return;
      final nicknames = channel.isDirect
          ? await _loadNicknames()
          : ChatNicknames.none;
      // Opening a message can take a while, and the person may have opened
      // the channel, or signed out, in the meantime.
      if (isDisposed ||
          token != _sessionToken?.value ||
          _unread.isViewing(channelId)) {
        return;
      }
      await _showAlert(
        alertFor(
          channel,
          me: _userId(),
          at: _clock(),
          reason: reason,
          nicknames: nicknames,
          hideNames: _choices.hideNames,
        ),
      );
    } catch (e) {
      debugPrint('[chat_alerts_controller.dart] No alert: $e');
    }
  }

  /// The alert for new messages in [channel]. It says where they are, such as
  /// "New messages in #family" or "New message from Ada", with the people of a
  /// direct message as [me] sees them, by nickname. It carries nothing of the
  /// message but, for [ChatAlertReason.mention], that it mentions the account.
  /// A chat with several people names them all rather than the sender. With
  /// [hideNames] it says only that there are chat updates.
  ///
  /// `wakeLabel` in `internal/push/service.go` words an iPhone's push the same
  /// way.
  static LocalAlert alertFor(
    ChatChannel channel, {
    required int? me,
    required DateTime at,
    ChatAlertReason reason = ChatAlertReason.message,
    ChatNicknames nicknames = ChatNicknames.none,
    bool hideNames = false,
  }) {
    final others = [
      if (channel.isDirect)
        for (final member in channel.members)
          if (member.id != me) nicknames.nameOf(member),
    ];
    final place = switch (others) {
      _ when !channel.isDirect => 'in #${channel.name}',
      [] => '',
      [final one] => 'from $one',
      [final one, final two] => 'in your chat with $one and $two',
      [...final most, final last] =>
        'in your chat with ${most.join(', ')}, and $last',
    };
    final noun = channel.unreadCount + channel.branchUnreadCount > 1
        ? 'messages'
        : 'message';
    return LocalAlert(
      id: idBase + channel.id % _idCount,
      at: at,
      title: switch (reason) {
        _ when hideNames => 'You have chat updates',
        // Only channels can be on mentions only, so a place is never missing.
        ChatAlertReason.mention => 'You were mentioned $place',
        ChatAlertReason.message when place.isEmpty => 'New direct $noun',
        ChatAlertReason.message => 'New $noun $place',
      },
      body: '',
      link: 'quark://app${AppRoutes.chatChannel('${channel.id}')}',
    );
  }

  /// Asks the phone to let the app show alerts. True once they are allowed.
  Future<bool> requestPermission() async {
    _asked = true;
    try {
      await _saveAsked();
      if (_permission != null) {
        _allowed = await _permission.requestPermission();
        _permissionKnown = _permission.hasLoaded;
      } else {
        await _askPermission();
        _allowed = await _areAllowed();
        _refused = !_allowed;
      }
    } catch (e) {
      debugPrint('[chat_alerts_controller.dart] Failed to ask: $e');
    }
    notifyListeners();
    return isAllowed;
  }

  /// Remembers that the person said not now, so Chat does not ask again.
  Future<void> declinePermission() async {
    _asked = true;
    try {
      await _saveAsked();
    } catch (e) {
      debugPrint('[chat_alerts_controller.dart] Failed to save: $e');
    }
  }

  /// Stops every chat alert for the account, or lets them through again. The
  /// switch moves at once; a failed save puts it back and sets [error].
  Future<void> setDoNotDisturb(bool on) =>
      _setSwitch(ChatAlertChoices.doNotDisturbKey, on);

  /// Keeps the names of channels and people out of the account's alerts, or
  /// shows them again (#5846), saved the way [setDoNotDisturb] is.
  Future<void> setHideNames(bool on) =>
      _setSwitch(ChatAlertChoices.hideNamesKey, on);

  Future<void> _setSwitch(String key, bool on) async {
    final before = _choices;
    _choices = ChatAlertChoices(
      doNotDisturb: key == ChatAlertChoices.doNotDisturbKey
          ? on
          : before.doNotDisturb,
      muted: before.muted,
      mentionsOnly: before.mentionsOnly,
      hideNames: key == ChatAlertChoices.hideNamesKey ? on : before.hideNames,
    );
    _isSaving = true;
    _error = null;
    notifyListeners();
    try {
      _take(
        await _updateMySettings(
          // Left out when off, which is how the Quark spells the default.
          (current) =>
              {...current, key: true}..removeWhere((k, _) => !on && k == key),
        ),
      );
    } catch (e) {
      _choices = before;
      _error = Errors.message(e, 'save your settings');
    }
    _isSaving = false;
    notifyListeners();
  }

  /// Sets which of channel [channelId]'s messages alert the account. Throws,
  /// changing nothing, when the Quark can't be read or can't save it. Ids of
  /// channels the account is no longer in are dropped along the way.
  Future<void> setLevel(int channelId, ChatAlertLevel level) async {
    final channels = {for (final c in await _listChannels()) c.id};
    _take(
      await _updateMySettings(
        (current) => ChatAlertChoices.withLevel(
          current,
          channelId,
          level,
          channels: channels,
        ),
      ),
    );
    notifyListeners();
  }

  static ValueListenable<String?> _appSession() =>
      AppSettings.instance.sessionTokenNotifier;

  static int? _appUserId() => AppSettings.instance.userId.value;

  static Future<ChatNicknames> _appNicknames() =>
      ChatNicknamesController.instance.load();

  static Stream<FileEvent> _appEvents() {
    EventsService.instance.start();
    return EventsService.instance.events;
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _lifecycle?.dispose();
    _sessionToken?.removeListener(_onSessionChanged);
    _permission?.removeListener(_onPermissionChanged);
    super.dispose();
  }
}
