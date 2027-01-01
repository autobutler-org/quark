import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, Widget;
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/chat_nicknames_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/models/chat_room.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/app_tunnel.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_channels_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/chat_key_service.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/chat_room_device.dart';
import 'package:quark/services/chat_room_keys.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/chat_room_platform.dart';
import 'package:quark/services/chat_room_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/voice_rooms.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show ChatRoomPersonItem, ChatRoomPictureItem, ConnectionMode;
import 'package:shared_preferences/shared_preferences.dart';

/// Joins the voice room of [channelId] as [joinId].
typedef ChatRoomJoin =
    Future<ChatRoomEntry> Function(
      int channelId, {
      required Uint8List joinId,
      required Uint8List announcement,
      required bool rejoin,
    });

/// Where this device is with a voice room.
enum ChatRoomPhase {
  /// In none.
  out,

  /// Joining one the user picked.
  joining,

  /// In one, hearing it.
  inside,

  /// Getting back into one whose connection dropped.
  reconnecting,
}

/// Someone in the room this device is in.
@immutable
class ChatRoomPerson {
  /// [userId], as this app hears them.
  const ChatRoomPerson({
    required this.userId,
    this.isTalking = false,
    this.isUnheard = false,
  });

  /// The account.
  final int userId;

  /// Whether their sound, decrypted here, is above a whisper.
  final bool isTalking;

  /// Whether this app can't play them: their announcement didn't open or isn't
  /// theirs, or what arrives doesn't decrypt.
  final bool isUnheard;
}

/// Voice rooms for the whole app (#5939): who is in each, and the one this
/// device is in.
///
/// [instance] is the app's, so a room goes on when its channel, or Chat, is
/// left. [rooms] follows `chat_room_changed`, and is read again at the start
/// and after every reconnect, since events have no replay.
///
/// One room at a time: [join] leaves any other. When the connection drops, the
/// app joins again by itself under a new `joinId`, after a short random wait,
/// for up to [VoiceRoomConfig.rejoinFor]. It does the same after
/// [VoiceRoomConfig.renewAfter], since a `joinId` must not outlive its
/// announcement. A room is left on [leave], sign-out, another Quark, and chat
/// locking.
///
/// Someone is heard only once `ChatRoomKeys.check` passed their announcement.
/// Anyone else stays listed, marked [ChatRoomPerson.isUnheard].
///
/// The first into a direct message's empty room also posts that they are in
/// voice (#5944), once connected, when the Quark's answer to the join asks for
/// it.
///
/// The camera (#5845) is off at every [join] and comes back by itself after a
/// dropped connection. A phone in the background, or locked, gives it back to
/// the system until Quark is on the screen again. [pictures] is everyone whose
/// camera is on, and [windowPicture] the one for the small window over the
/// other pages.
///
/// A [ChatRoomDevice] keeps the room going with the phone locked or another
/// app open (#5942). A phone call mutes this device and silences the room
/// until it ends. A computer that slept for longer than
/// [VoiceRoomConfig.rejoinFor] leaves the room as it wakes, so nobody is heard
/// by surprise the next morning.
///
/// What the user should be told, such as why a room was left, comes out of
/// [notices].
///
/// With [enabled] false, [rooms] stays empty, [join] does nothing, and the
/// Quark is never asked.
class ChatRoomController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller on the app's services unless overridden.
  ChatRoomController({
    this.enabled = voiceRoomsEnabled,
    bool isWeb = kIsWeb,
    String? Function()? unavailableReason,
    ChatRoomMedia Function(void Function(ChatRoomMediaEvent event) onEvent)?
    newMedia,
    ChatRoomDevice Function(void Function(ChatRoomDeviceEvent event) onEvent)?
    newDevice,
    ValueListenable<bool>? hidesNames,
    Future<List<ChatRoom>?> Function()? fetchRooms,
    Future<List<ChatRoomMember>> Function(int channelId)? fetchMembers,
    ChatRoomJoin? joinRoom,
    Future<void> Function(int channelId, Uint8List joinId)? leaveRoom,
    Future<void> Function(
      int channelId, {
      required int userId,
      required Uint8List joinId,
    })?
    removeFromRoom,
    Future<ChatMessage> Function(
      int channelId,
      int keyVersion,
      Uint8List ciphertext,
    )?
    postMessage,
    Future<ChatPublicKeys?> Function(int userId)? fetchPublicKeys,
    Future<List<ChatMember>> Function(int channelId)? listMembers,
    ChatNicknames Function()? nicknames,
    ChatChannelKeysController? channelKeys,
    ChatIdentityTrustStore? trustStore,
    ChatIdentity? Function()? identity,
    ChatCrypto? Function()? crypto,
    int? Function()? userId,
    (String?, String?) Function()? account,
    Listenable? accountChanges,
    Uri Function(String path)? resolveUrl,
    bool? Function()? usesTunnel,
    Listenable? connectionChanges,
    Future<void> Function()? openTunnelVoice,
    Future<void> Function()? closeTunnelVoice,
    DateTime Function()? now,
    Random? random,
  }) : _unavailableReason =
           unavailableReason ?? (() => chatRoomUnavailableReason),
       _newMedia = newMedia ?? ChatRoomMedia.new,
       _newDevice = newDevice ?? ChatRoomDevice.new,
       _givenHidesNames = hidesNames,
       _fetchRooms = fetchRooms ?? ChatRoomService.fetchRooms,
       _fetchMembers = fetchMembers ?? ChatRoomService.fetchMembers,
       _joinRoom = joinRoom ?? ChatRoomService.join,
       _leaveRoom = leaveRoom ?? ChatRoomService.leave,
       _removeFromRoom = removeFromRoom ?? ChatRoomService.remove,
       _postMessage = postMessage ?? ChatMessagesService.postMessage,
       _listMembers = listMembers ?? ChatChannelsService.listMembers,
       _nicknames =
           nicknames ?? (() => ChatNicknamesController.instance.nicknames),
       _givenChannelKeys = channelKeys,
       _givenTrustStore = trustStore,
       _fetchPublicKeys = fetchPublicKeys ?? ChatKeyService.fetchForUser,
       _identity = identity ?? (() => ChatKeysController.instance.identity),
       _crypto = crypto ?? (() => ChatKeysController.instance.crypto),
       _userId = userId ?? (() => AppSettings.instance.userId.value),
       _account =
           account ??
           (() => (
             AppSettings.instance.activeHost,
             AppSettings.instance.sessionToken,
           )),
       _givenAccountChanges = accountChanges,
       _resolveUrl = resolveUrl ?? absoluteApiUri,
       _usesTunnel = usesTunnel ?? _appUsesTunnel,
       _givenConnectionChanges = connectionChanges,
       _openTunnelVoice = openTunnelVoice ?? appTunnel.openVoice,
       _closeTunnelVoice = closeTunnelVoice ?? appTunnel.closeVoice,
       _now = now ?? DateTime.now,
       _random = random ?? Random(),
       _isWeb = isWeb;

  /// The app's rooms.
  static final instance = ChatRoomController();

  /// Whether requests go through the app's own tunnel. Not so on a household's
  /// own network, where the whole device is connected.
  static bool? _appUsesTunnel() =>
      ConnectionController.instance.mode == ConnectionMode.offline
      ? null
      : appTunnel.carries(apiBaseUri);

  static const _mutedKey = 'chat_room_muted';
  static const _microphoneKey = 'chat_room_microphone';
  static const _cameraKey = 'chat_room_camera';

  /// Whether this build has voice rooms at all.
  final bool enabled;
  final bool _isWeb;

  /// Whether the Quark has voice rooms too: an older one has no such route
  /// (#5945), and one that runs as several instances says it has none (#5970).
  /// False until it has listed them.
  bool get isOffered => enabled && _isOffered;
  bool _isOffered = false;

  /// Why rooms can be seen here but not joined, ready to show, or null when
  /// they can: a browser may lack what encrypted sound needs (#5940).
  String? get unavailableReason => _unavailableReason();
  final String? Function() _unavailableReason;

  final ChatRoomMedia Function(void Function(ChatRoomMediaEvent event) onEvent)
  _newMedia;
  final ChatRoomDevice Function(
    void Function(ChatRoomDeviceEvent event) onEvent,
  )
  _newDevice;
  final ValueListenable<bool>? _givenHidesNames;
  final Future<List<ChatRoom>?> Function() _fetchRooms;
  final Future<List<ChatRoomMember>> Function(int channelId) _fetchMembers;
  final ChatRoomJoin _joinRoom;
  final Future<void> Function(int channelId, Uint8List joinId) _leaveRoom;
  final Future<void> Function(
    int channelId, {
    required int userId,
    required Uint8List joinId,
  })
  _removeFromRoom;
  final Future<ChatMessage> Function(
    int channelId,
    int keyVersion,
    Uint8List ciphertext,
  )
  _postMessage;
  final Future<ChatPublicKeys?> Function(int userId) _fetchPublicKeys;
  final Future<List<ChatMember>> Function(int channelId) _listMembers;
  final ChatNicknames Function() _nicknames;
  final ChatChannelKeysController? _givenChannelKeys;
  final ChatIdentityTrustStore? _givenTrustStore;
  final ChatIdentity? Function() _identity;
  final ChatCrypto? Function() _crypto;
  final int? Function() _userId;
  final (String?, String?) Function() _account;
  final Listenable? _givenAccountChanges;
  final Uri Function(String path) _resolveUrl;

  /// Whether the Quark is reached through the app's tunnel, which carries no
  /// sound by itself, or null while it isn't reached at all.
  final bool? Function() _usesTunnel;
  final Listenable? _givenConnectionChanges;

  /// Opens and closes the way for sound through the tunnel (#5941).
  final Future<void> Function() _openTunnelVoice;
  final Future<void> Function() _closeTunnelVoice;
  final DateTime Function() _now;
  final Random _random;

  late final ChatChannelKeysController _channelKeys =
      _givenChannelKeys ?? ChatChannelKeysController.instance;
  late final ChatIdentityTrustStore _trustStore =
      _givenTrustStore ?? ChatIdentityTrustStore.instance;
  late final ChatRoomKeys _keys = ChatRoomKeys(
    channelKeys: _channelKeys,
    trustStore: _trustStore,
    fetchPublicKeys: _fetchPublicKeys,
  );
  late final Listenable _accountChanges =
      _givenAccountChanges ??
      Listenable.merge([
        AppSettings.instance.sessionTokenNotifier,
        AppSettings.instance.activeHostNotifier,
        ChatKeysController.instance,
      ]);

  late final Listenable _connectionChanges =
      _givenConnectionChanges ?? ConnectionController.instance;

  bool _started = false;
  (String?, String?)? _signedIn;
  StreamSubscription<FileEvent>? _events;
  StreamSubscription<void>? _reconnects;

  final Map<int, List<int>> _rooms = {};
  int _roomReads = 0;

  /// Reads [_rooms] again after a read that failed.
  Timer? _readAgain;

  /// The accounts seen in a room, and the channels being asked who they are.
  final Map<int, ChatMemberUser> _accounts = {};
  final Set<int> _naming = {};

  _Stay? _stay;
  bool _muted = false;

  /// The microphone chosen on this device, or null for the system's default.
  String? _microphone;

  /// The camera chosen on this device, or null for the system's default. A
  /// phone's is never kept: it starts with the front one.
  String? _camera;

  /// Whether this is a phone whose screen shows something else.
  bool _inBackground = false;
  AppLifecycleListener? _lifecycle;

  /// What shows the room's pictures in its channel right now.
  final Set<Object> _channelViews = {};

  late final ChatRoomDevice _device = _newDevice(_onDeviceEvent);
  late final Listenable _hidesNames =
      _givenHidesNames ?? ChatAlertsController.instance;

  /// What [_device] was last told, and the telling still under way.
  ChatRoomStatus? _shown;
  Future<void> _showing = Future.value();

  /// Done once the last room's sound is closed.
  Future<void> _soundClosed = Future.value();

  /// Whether a phone call has the sound.
  bool _interrupted = false;
  bool _hasHeadset = false;
  bool _hasEarpiece = false;
  ChatRoomOutput _output = ChatRoomOutput.speaker;
  final _notices = StreamController<String>.broadcast();

  /// What the user should be told, ready to show.
  Stream<String> get notices => _notices.stream;

  /// The accounts in each channel's room, for the rooms with someone in them.
  Map<int, List<int>> get rooms => Map.unmodifiable(_rooms);

  /// The accounts in [channelId]'s room, in the order they joined.
  List<int> peopleIn(int channelId) =>
      List.unmodifiable(_rooms[channelId] ?? const <int>[]);

  /// Whether [channelId]'s room has no place left.
  bool isFull(int channelId) =>
      peopleIn(channelId).length >= VoiceRoomConfig.maxPeople;

  /// Where this device is with a room.
  ChatRoomPhase get phase => _stay?.phase ?? ChatRoomPhase.out;

  /// Whether this device is in a room, on its way into one or getting back into
  /// one: what pauses other sound when it turns true, and keeps the microphone
  /// from being recorded (#5943). A reconnect leaves it true.
  bool get isIn => _stay != null;

  /// The channel whose room this device is in, or on its way into. Null when
  /// it is in none.
  int? get channelId => _stay?.channelId;

  /// What the room is called, as given to [join].
  String get title => _stay?.title ?? '';

  /// Whether this account may talk in the room, rather than only listen.
  bool get canTalk => _stay?.canTalk ?? false;

  /// Whether nothing this device's microphone hears is sent. While
  /// reconnecting, whether that will be so once back inside.
  bool get isMuted => switch (_stay) {
    null => true,
    final stay when stay.phase == ChatRoomPhase.reconnecting =>
      !_wantsMicrophone(stay),
    final stay => !stay.microphoneOn,
  };

  /// The microphones there are to choose from (#5986), besides the system's
  /// default. Empty while there is nothing to choose: with only one, without
  /// the right to talk, and where the app can't switch.
  List<ChatRoomMicrophone> get microphones => switch (_stay) {
    final stay? when stay.canTalk && stay.microphones.length > 1 =>
      List.unmodifiable(stay.microphones),
    _ => const [],
  };

  /// The microphone in use, or to be used once it opens, by its id. Null is the
  /// system's default.
  String? get microphoneId => _stay?.microphoneId;

  /// Whether this account can turn a camera on: it may talk, and the Quark is
  /// new enough to carry one.
  bool get offersCamera =>
      canTalk &&
      (phase == ChatRoomPhase.reconnecting ||
          (_stay?.media?.allowsCamera ?? false));

  /// Whether the camera is on, or will be once it has started, the connection
  /// is back, or the phone shows Quark again.
  bool get isCameraOn => _stay?.wantsCamera ?? false;

  /// The cameras there are to choose from, while one is on. Empty while there
  /// is nothing to choose. A phone has the front and the back one.
  List<ChatRoomCamera> get cameras => switch (_stay) {
    final stay? when stay.cameraOpen => List.unmodifiable(stay.cameras),
    _ => const [],
  };

  /// The camera in use, by its id.
  String? get cameraId => _stay?.media?.cameraId;

  /// Whether [cameras] are the front and the back of a phone, for
  /// [flipCamera].
  bool get canFlipCamera => cameras.contains(ChatRoomCamera.back);

  /// Everyone in the room whose camera is on, for the chat widgets, in the
  /// order they joined.
  List<ChatRoomPictureItem> get pictures {
    final stay = _stay;
    if (stay == null) return const [];
    final items = {for (final p in personItems(stay.channelId)) p.id: p};
    return [
      for (final m in stay.members)
        if (stay.camerasOn.contains(m.identity))
          ChatRoomPictureItem(
            person:
                items['${m.userId}'] ??
                ChatRoomPersonItem(id: '${m.userId}', name: nameOf(m.userId)),
            isShowing: stay.camerasShowing.contains(m.identity),
            isOwn: m.identity == stay.identity,
          ),
    ];
  }

  /// The picture of the account [userId], or null while their camera is off.
  Widget? pictureOf(int userId) {
    final stay = _stay;
    final identity = stay?.members
        .where((m) => m.userId == userId)
        .firstOrNull
        ?.identity;
    return identity == null ? null : stay?.media?.pictureOf(identity);
  }

  /// The picture for the small window over the pages: whoever talks, or talked
  /// last, and this account's own only when no one else has a camera on. Null
  /// while the channel shows them all, once the window was closed, and with no
  /// camera on.
  ChatRoomPictureItem? get windowPicture {
    final stay = _stay;
    if (stay == null || stay.windowClosed || _channelViews.isNotEmpty) {
      return null;
    }
    final shown = pictures;
    final others = shown.where((p) => !p.isOwn);
    return others
            .where((p) => p.person.id == '${stay.lastTalking}')
            .firstOrNull ??
        others.firstOrNull ??
        shown.firstOrNull;
  }

  /// Closes the small window until the channel was opened again.
  void closeWindow() {
    _stay?.windowClosed = true;
    notifyListeners();
  }

  /// Says whether [view] shows the room's pictures in its channel, so that
  /// they need no window.
  void setShownInChannel(Object view, {required bool isShown}) {
    if (!(isShown ? _channelViews.add(view) : _channelViews.remove(view))) {
      return;
    }
    if (isShown) _stay?.windowClosed = false;
    notifyListeners();
  }

  /// What the room's sound can come out of on this phone. An earpiece is not
  /// offered next to headphones, which a phone sends the sound to over it.
  List<ChatRoomOutput> get outputs => [
    if (_hasHeadset) ChatRoomOutput.headset,
    ChatRoomOutput.speaker,
    if (_hasEarpiece && !_hasHeadset) ChatRoomOutput.earpiece,
  ];

  /// Where the room's sound comes out.
  ChatRoomOutput get output => _output;

  /// Moves the room's sound to [output], one of [outputs].
  void setOutput(ChatRoomOutput output) {
    if (!outputs.contains(output)) return;
    _output = output;
    final stay = _stay;
    final clearMic = stay != null && _conflictsWithOutput(stay, output);
    if (clearMic) stay.microphoneId = null;
    notifyListeners();
    if (clearMic) {
      unawaited(
        stay.inTurn(() async {
          if (!_isCurrent(stay)) return;
          await _useMicrophone(stay, stay.microphoneId);
        }),
      );
    }
  }

  /// Everyone in the room this device is in, once [phase] is
  /// [ChatRoomPhase.inside].
  List<ChatRoomPerson> get people {
    final stay = _stay;
    if (stay == null) return const [];
    return [
      for (final m in stay.members)
        ChatRoomPerson(
          userId: m.userId,
          isTalking:
              stay.talking.contains(m.identity) &&
              (m.identity != stay.identity || !isMuted),
          isUnheard:
              stay.refused.contains(m.identity) ||
              stay.unreadable.contains(m.identity),
        ),
    ];
  }

  /// What [userId] is called in chat, or `Someone` until their channel's
  /// members have loaded.
  String nameOf(int userId) => switch (_accounts[userId]) {
    null => 'Someone',
    final account => _nicknames().nameOf(account),
  };

  /// The version of [userId]'s picture, for `UserAvatar`.
  int? avatarVersionOf(int userId) => _accounts[userId]?.avatarUpdatedAt;

  /// Who is in [channelId]'s room, for the chat widgets. Who is talking, and
  /// who can't be heard, is known only in the room this device is in.
  List<ChatRoomPersonItem> personItems(int channelId) {
    final heard = {
      if (channelId == this.channelId)
        for (final p in people) p.userId: p,
    };
    return [
      for (final id in _rooms[channelId] ?? const <int>[])
        ChatRoomPersonItem(
          id: '$id',
          name: nameOf(id),
          isYou: id == _userId(),
          isTalking: heard[id]?.isTalking ?? false,
          unplayableReason: heard[id]?.isUnheard ?? false
              ? Errors.voiceRoomUnheard
              : null,
        ),
    ];
  }

  /// The names of everyone talking in the room this device is in.
  List<String> get talkingNames => [
    for (final p in people)
      if (p.isTalking) nameOf(p.userId),
  ];

  /// Learns the accounts in [channelId]'s room this device has no name for.
  Future<void> _learnNames(int channelId) async {
    if (peopleIn(channelId).every(_accounts.containsKey)) return;
    if (!_naming.add(channelId)) return;
    final account = _signedIn;
    try {
      final members = await _listMembers(channelId);
      if (isDisposed || account != _signedIn) return;
      _keepAccounts(members);
      notifyListeners();
    } catch (e) {
      debugPrint('[chat_room_controller.dart] names in $channelId: $e');
    } finally {
      _naming.remove(channelId);
    }
  }

  void _keepAccounts(List<ChatMember> members) {
    for (final member in members) {
      for (final user in member.accounts) {
        _accounts[user.id] = user;
      }
    }
  }

  /// Posts the message that says this account is in voice to [stay]'s direct
  /// message (#5944). Left before it went out, or failing, it posts nothing.
  Future<void> _sayInVoice(_Stay stay, int me) async {
    final channelId = stay.channelId;
    try {
      if (!_accounts.containsKey(me)) {
        final members = await _listMembers(channelId);
        if (!_isCurrent(stay)) return;
        _keepAccounts(members);
      }
      final crypto = _crypto();
      final version = _channelKeys.currentVersion(channelId);
      final key = _channelKeys.keyFor(channelId, version);
      if (crypto == null || key == null) throw StateError('chat is locked');
      await _postMessage(
        channelId,
        version,
        crypto.encrypt(
          encodeAttachmentMessage(
            inVoiceText(nameOf(me)),
            const [],
            inVoice: true,
          ),
          key,
          additionalData: crypto.messageAad(
            channelId: channelId,
            keyVersion: version,
          ),
        ),
      );
    } catch (e) {
      debugPrint('[chat_room_controller.dart] say in voice $channelId: $e');
    }
  }

  /// Follows the Quark's events and the account. Call once at startup; the
  /// arguments are for tests. Does nothing unless [enabled].
  void start({Stream<FileEvent>? events, Stream<void>? reconnects}) {
    if (!enabled || _started) return;
    _started = true;
    _signedIn = _account();
    _events = (events ?? EventsService.instance.events).listen(_onEvent);
    _reconnects = (reconnects ?? EventsService.instance.reconnects).listen(
      (_) => _readAll(),
    );
    _accountChanges.addListener(_onAccountChanged);
    _channelKeys.addListener(_onKeysChanged);
    _trustStore.addListener(_onTrustChanged);
    _connectionChanges.addListener(_onConnectionChanged);
    addListener(_showOnDevice);
    _hidesNames.addListener(_showOnDevice);
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)) {
      _lifecycle = AppLifecycleListener(
        onHide: () => _setInBackground(true),
        onShow: () => _setInBackground(false),
      );
    }
    unawaited(_loadChoices());
    _readAll();
  }

  Future<void> _loadChoices() async {
    final prefs = await SharedPreferences.getInstance();
    _muted = prefs.getBool(_mutedKey) ?? false;
    _microphone = prefs.getString(_microphoneKey);
    _camera = prefs.getString(_cameraKey);
  }

  /// Joins [channel]'s room, called [title] in the room bar, leaving any
  /// other. A refusal leaves this device in no room and is explained in
  /// [notices].
  Future<void> join(ChatChannel channel, {required String title}) async {
    if (!enabled || channel.anonymous || !channel.canRead) return;
    if (_stay?.channelId == channel.id) return;
    if (unavailableReason case final reason?) return _notices.add(reason);
    unawaited(leave());
    final stay = _stay = _Stay(channel.id, title, isDirect: channel.isDirect);
    _watchForSleep(stay);
    notifyListeners();
    try {
      await _loadChoices();
      stay
        ..microphoneId = _microphone
        ..cameraId = _camera;
      await _enter(stay, rejoin: false);
    } catch (e) {
      debugPrint('[chat_room_controller.dart] join ${channel.id}: $e');
      _end(
        stay,
        notice: Errors.voiceRoomJoin(
          e,
          isBrowser: _isWeb,
          host: _resolveUrl('').host,
        ),
      );
    }
  }

  /// Leaves the room this device is in, if any.
  Future<void> leave() async {
    final stay = _stay;
    if (stay == null) return;
    _end(stay);
    await _tellLeft(stay.channelId, stay.joinId);
  }

  /// [userId]'s stay in [channelId]'s room right now, for [remove], or null
  /// when they aren't in it.
  Future<ChatRoomMember?> stayOf(int channelId, int userId) async =>
      (await _fetchMembers(
        channelId,
      )).where((m) => m.userId == userId).firstOrNull;

  /// Takes [member] out of [channelId]'s room (#6011). Nothing happens when
  /// that stay is over, even if they have joined again since.
  Future<void> remove(int channelId, ChatRoomMember member) =>
      _removeFromRoom(channelId, userId: member.userId, joinId: member.joinId);

  Future<void> _tellLeft(int channelId, Uint8List? joinId) async {
    if (joinId == null) return;
    try {
      await _leaveRoom(channelId, joinId);
    } catch (e) {
      // The Quark notices the closed connection by itself.
      debugPrint('[chat_room_controller.dart] leave $channelId: $e');
    }
  }

  /// Mutes the microphone or turns it on, and remembers it on this device for
  /// the next room. Turning it on asks for the microphone if this room hasn't
  /// used it yet.
  Future<void> setMuted(bool muted) async {
    final stay = _stay;
    if (stay == null || !stay.canTalk) return;
    _muted = muted;
    unawaited(
      SharedPreferences.getInstance().then((p) => p.setBool(_mutedKey, muted)),
    );
    stay.wantsMicrophone = !muted;
    // The phone does not always say that a call ended.
    if (!muted && _interrupted) await _setInterrupted(false);
    await _applyMicrophone(stay);
  }

  /// Re-reads the system's microphones for the active room (#6038), so opening
  /// the picker reflects devices plugged in or removed on Linux, where
  /// `flutter_webrtc` emits no hot-plug events.
  Future<void> refreshMicrophones() async {
    if (_stay case final stay?) await _followMicrophones(stay);
  }

  /// Moves to the microphone [id], one of [microphones], or to the system's
  /// default for null, and remembers it on this device. One that can't be
  /// opened leaves everything as it was and is explained in [notices].
  Future<void> chooseMicrophone(String? id) async {
    final stay = _stay;
    if (stay == null || !stay.canTalk) return;
    await stay.inTurn(() async {
      if (!_isCurrent(stay)) return;
      final beforeOutput = _output;
      final nextOutput = _outputForMicrophone(stay, id);
      if (nextOutput != beforeOutput) {
        _output = nextOutput;
        notifyListeners();
        await _showing;
        if (!_isCurrent(stay)) return;
      }
      if (!await _useMicrophone(stay, id)) {
        if (_output != beforeOutput && outputs.contains(beforeOutput)) {
          _output = beforeOutput;
          notifyListeners();
        }
        return _tell(stay, Errors.voiceRoomMicrophoneSwitchFailed);
      }
      _microphone = id;
      final prefs = await SharedPreferences.getInstance();
      await (id == null
          ? prefs.remove(_microphoneKey)
          : prefs.setString(_microphoneKey, id));
    });
  }

  static bool _hasBluetoothHeadset(_Stay stay) =>
      stay.microphones.any((m) => m.isBluetooth);

  static bool _isBluetoothMicrophone(_Stay stay, String? id) =>
      id != null && stay.microphones.any((m) => m.id == id && m.isBluetooth);

  static bool _onlyBluetoothHeadset(_Stay stay) =>
      _hasBluetoothHeadset(stay) &&
      stay.microphones.where((m) => !m.isBluetooth).length <= 1;

  bool _conflictsWithOutput(_Stay stay, ChatRoomOutput output) {
    final id = stay.microphoneId;
    if (id == null) return false;
    final isBluetooth = _isBluetoothMicrophone(stay, id);
    return output == ChatRoomOutput.headset
        ? _hasBluetoothHeadset(stay) && !isBluetooth
        : isBluetooth;
  }

  ChatRoomOutput _outputForMicrophone(_Stay stay, String? id) {
    if (id == null) return _output;
    if (_isBluetoothMicrophone(stay, id)) {
      return outputs.contains(ChatRoomOutput.headset)
          ? ChatRoomOutput.headset
          : _output;
    }
    if (_output == ChatRoomOutput.headset && _onlyBluetoothHeadset(stay)) {
      return ChatRoomOutput.speaker;
    }
    return _output;
  }

  void _alignOutputWithMicrophone(_Stay stay) {
    final wanted = _outputForMicrophone(stay, stay.microphoneId);
    if (wanted == _output) return;
    _output = wanted;
    notifyListeners();
  }

  /// Turns the camera on or off. One that doesn't start is off again, and
  /// [notices] says why.
  Future<void> setCameraOn(bool on) async {
    final stay = _stay;
    if (stay == null || on && !offersCamera) return;
    stay.wantsCamera = on;
    notifyListeners();
    await _applyCamera(stay);
  }

  /// Moves to the camera [id], one of [cameras], and remembers it on this
  /// device. One that can't be opened leaves the one before, and is explained
  /// in [notices].
  Future<void> chooseCamera(String id) async {
    final stay = _stay;
    final media = stay?.media;
    if (stay == null || media == null || !stay.cameraOpen) return;
    try {
      await media.useCamera(id);
    } catch (e) {
      debugPrint('[chat_room_controller.dart] switch camera: $e');
      // Turned off, or off by itself, in the meantime.
      if (!stay.cameraOpen || !identical(media, stay.media)) return;
      return _tell(stay, Errors.voiceRoomCameraSwitchFailed);
    }
    stay.cameraId = id;
    if (_isCurrent(stay)) notifyListeners();
    if (id == ChatRoomCamera.front.id || id == ChatRoomCamera.back.id) return;
    _camera = id;
    await (await SharedPreferences.getInstance()).setString(_cameraKey, id);
  }

  /// Moves a phone's camera from the front to the back, or the other way.
  Future<void> flipCamera() => chooseCamera(
    (cameraId == ChatRoomCamera.back.id
            ? ChatRoomCamera.front
            : ChatRoomCamera.back)
        .id,
  );

  void _setInBackground(bool inBackground) {
    _inBackground = inBackground;
    if (_stay case final stay?) unawaited(_applyCamera(stay));
  }

  /// Makes the camera match what [stay] wants, one change at a time.
  Future<void> _applyCamera(_Stay stay) async {
    if (stay.applyingCamera) return;
    stay.applyingCamera = true;
    bool wants() => stay.wantsCamera && stay.canTalk && !_inBackground;
    try {
      while (_isCurrent(stay) &&
          stay.phase == ChatRoomPhase.inside &&
          wants() != stay.cameraOpen) {
        final media = stay.media!;
        if (stay.cameraOpen) {
          stay.cameraOpen = false;
          notifyListeners();
          try {
            await media.closeCamera();
          } catch (e) {
            debugPrint('[chat_room_controller.dart] close camera: $e');
          }
          continue;
        }
        try {
          await _openCamera(stay, media);
        } catch (e) {
          debugPrint('[chat_room_controller.dart] camera: $e');
          // Not wanted any more, or not by this connection.
          if (!identical(media, stay.media) || !wants()) continue;
          stay.wantsCamera = false;
          _tell(stay, Errors.voiceRoomCamera(e, web: _isWeb));
          notifyListeners();
          continue;
        }
        if (!identical(media, stay.media)) continue;
        stay.cameraOpen = true;
        // A browser says what there is only now.
        await _readCameras(stay);
      }
    } finally {
      stay.applyingCamera = false;
    }
  }

  /// Opens the camera [stay] is to use, or the system's default when that one
  /// is gone or won't open.
  Future<void> _openCamera(_Stay stay, ChatRoomMedia media) async {
    try {
      await media.openCamera(stay.cameraId);
    } on ChatRoomCameraFailed catch (e) {
      if (stay.cameraId == null || e.problem == ChatRoomCameraProblem.denied) {
        rethrow;
      }
      await media.openCamera();
      stay.cameraId = null;
    }
  }

  /// Reads which cameras there are.
  Future<void> _readCameras(_Stay stay) async {
    final media = stay.media;
    if (media == null || !stay.cameraOpen) return;
    try {
      final listed = await media.cameras();
      if (!identical(media, stay.media)) return;
      stay.cameras = listed;
    } catch (e) {
      debugPrint('[chat_room_controller.dart] cameras: $e');
    }
    if (_isCurrent(stay)) notifyListeners();
  }

  /// Tells the user [notice] unless [stay] is over.
  void _tell(_Stay stay, String notice) {
    if (_isCurrent(stay)) _notices.add(notice);
  }

  /// Moves [stay] to the microphone [id]: now if it is open, and otherwise
  /// when it opens. False when it can't be opened, and nothing changed.
  Future<bool> _useMicrophone(_Stay stay, String? id) async {
    final media = stay.media;
    if (media != null && stay.microphoneOpen) {
      try {
        await media.useMicrophone(id);
      } catch (e) {
        debugPrint('[chat_room_controller.dart] switch microphone: $e');
        // Closed in the meantime, it opens as the new one.
        if (identical(media, stay.media) && stay.microphoneOpen) return false;
      }
    }
    stay.microphoneId = id;
    if (_isCurrent(stay)) notifyListeners();
    return true;
  }

  /// Opens the microphone [stay] is to use, or the system's default when that
  /// one is gone or won't open.
  Future<void> _openMicrophone(_Stay stay, ChatRoomMedia media) =>
      stay.inTurn(() async {
        final id = stay.microphoneId;
        try {
          await media.openMicrophone(id);
        } on ChatRoomMicrophoneDenied {
          rethrow;
        } catch (e) {
          if (id == null || !identical(media, stay.media)) rethrow;
          debugPrint('[chat_room_controller.dart] chosen microphone: $e');
          await media.openMicrophone();
          stay.microphoneId = null;
          final listed = await _listMicrophones(media);
          if (listed.any((m) => m.id == id)) {
            _tell(stay, Errors.voiceRoomMicrophoneSwitchFailed);
          } else if (stay.microphoneUsed) {
            _tell(stay, Errors.voiceRoomMicrophoneGone);
          }
        }
        stay.microphoneUsed = true;
        if (identical(media, stay.media)) stay.microphoneOpen = true;
      });

  Future<List<ChatRoomMicrophone>> _listMicrophones(ChatRoomMedia media) async {
    try {
      return await media.microphones();
    } catch (e) {
      debugPrint('[chat_room_controller.dart] microphones: $e');
      return const [];
    }
  }

  /// Reads which microphones there are, and leaves one that is gone or stopped
  /// working for the system's default.
  Future<void> _followMicrophones(_Stay stay) => stay.inTurn(() async {
    final media = stay.media;
    if (media == null || !_isCurrent(stay)) return;
    final listed = await _listMicrophones(media);
    if (!_isCurrent(stay) || !identical(media, stay.media)) return;
    stay.microphones = listed;
    notifyListeners();
    final id = stay.microphoneId;
    if (!stay.microphoneOpen) {
      // A browser lists none before the microphone is allowed.
      if (listed.isNotEmpty && !listed.any((m) => m.id == id)) {
        stay.microphoneId = null;
        notifyListeners();
      }
      _alignOutputWithMicrophone(stay);
      return;
    }
    final isGone = id != null && !listed.any((m) => m.id == id);
    if (!isGone && await _useMicrophone(stay, id)) {
      _alignOutputWithMicrophone(stay);
      return;
    }
    if (await _useMicrophone(stay, null)) {
      if (id != null) _tell(stay, Errors.voiceRoomMicrophoneGone);
      return;
    }
    // Not even the default works. Turning mute off tries again.
    stay
      ..microphoneId = null
      ..microphoneOpen = false
      ..microphoneOn = false
      ..wantsMicrophone = false;
    _tell(stay, Errors.voiceRoomMicrophoneFailed);
    if (_isCurrent(stay)) notifyListeners();
    await media.closeMicrophone();
  });

  /// Tells the device about the room, one change after the other. Skips what
  /// changed again before its turn.
  void _showOnDevice() {
    if (_status == _shown) return;
    _showing = _showing.then((_) async {
      final status = isDisposed ? null : _status;
      if (status == _shown) return;
      _shown = status;
      if (status != null) return _device.show(status);
      _interrupted = false;
      _output = _hasHeadset ? ChatRoomOutput.headset : ChatRoomOutput.speaker;
      await _device.leave(soundClosed: _soundClosed);
    });
  }

  ChatRoomStatus? get _status => switch (_stay) {
    null => null,
    final stay => (
      title: _isNameHidden ? VoiceRoomConfig.hiddenTitle : stay.title,
      isMuted: isMuted,
      canTalk: stay.canTalk,
      isInside: stay.phase == ChatRoomPhase.inside,
      output: _output,
      hasHeadset: _hasHeadset,
    ),
  };

  bool get _isNameHidden => switch (_hidesNames) {
    final ValueListenable<bool> given => given.value,
    // Until the account's choice is read, it may be to hide them.
    final ChatAlertsController alerts => !alerts.hasLoaded || alerts.hideNames,
    _ => true,
  };

  void _onDeviceEvent(ChatRoomDeviceEvent event) {
    if (isDisposed || _stay == null) return;
    switch (event) {
      case ChatRoomDeviceMuted(:final isMuted):
        unawaited(setMuted(isMuted));
      case ChatRoomDeviceLeft():
        unawaited(leave());
      case ChatRoomDeviceInterrupted(:final isInterrupted):
        unawaited(_setInterrupted(isInterrupted));
      case ChatRoomDeviceOutputs(:final hasHeadset, :final hasEarpiece):
        final isNew = hasHeadset && !_hasHeadset;
        _hasHeadset = hasHeadset;
        _hasEarpiece = hasEarpiece;
        if (isNew) {
          _output = ChatRoomOutput.headset;
        } else if (!outputs.contains(_output)) {
          _output = ChatRoomOutput.speaker;
        }
        notifyListeners();
        if (_stay case final stay?) unawaited(_followMicrophones(stay));
    }
  }

  Future<void> _setInterrupted(bool interrupted) async {
    final stay = _stay;
    if (stay == null) return;
    _interrupted = interrupted;
    notifyListeners();
    await stay.media?.setPaused(interrupted);
    await _applyMicrophone(stay);
  }

  bool _wantsMicrophone(_Stay stay) => stay.wantsMicrophone && !_interrupted;

  /// Notes that a computer is awake, for [_leaveIfSlept] to see when it
  /// wasn't. A phone in a room isn't put to sleep, except by a long phone call,
  /// which the room outlives.
  void _watchForSleep(_Stay stay) {
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      return;
    }
    stay
      ..awakeAt = _now()
      ..wakeCheck = Timer.periodic(VoiceRoomConfig.wakeCheckEvery, (_) {
        if (!_leaveIfSlept(stay)) stay.awakeAt = _now();
      });
  }

  /// Leaves [stay]'s room if this computer slept too long to go on with it.
  bool _leaveIfSlept(_Stay stay) {
    final awakeAt = stay.awakeAt;
    if (awakeAt == null ||
        _now().difference(awakeAt) <=
            VoiceRoomConfig.rejoinFor + VoiceRoomConfig.wakeCheckEvery) {
      return false;
    }
    _end(stay, notice: Errors.voiceRoomLost(null));
    unawaited(_tellLeft(stay.channelId, stay.joinId));
    return true;
  }

  bool _isCurrent(_Stay stay) => identical(stay, _stay) && !isDisposed;

  /// Forgets [stay] and closes its sound, telling the user [notice].
  void _end(_Stay stay, {String? notice}) {
    if (!_isCurrent(stay)) return;
    _stay = null;
    _soundClosed = stay.dropMedia();
    stay.giveUp?.cancel();
    stay.wakeCheck?.cancel();
    if (notice != null) _notices.add(notice);
    notifyListeners();
  }

  /// Gets [stay] into its room under a new `joinId`.
  Future<void> _enter(_Stay stay, {required bool rejoin}) async {
    final channelId = stay.channelId;
    if (await _channelKeys.ensureKeys(channelId)) {
      throw const MessageException(Errors.voiceRoomWaitingForKey);
    }
    if (!_isCurrent(stay)) return;
    final crypto = _crypto();
    final me = _userId();
    if (crypto == null || me == null) throw StateError('chat is locked');
    final joinId = stay.joinId = crypto.newJoinId();
    stay.joinIds.add(ChatRoomMember.identityOf(me, joinId));
    final version = _channelKeys.currentVersion(channelId);
    final entry = await _announce(stay, version, rejoin: rejoin);
    if (!_isCurrent(stay)) return _tellLeft(channelId, joinId);

    // The phone's sound is set up before anything plays or records.
    await _showing;
    if (!_isCurrent(stay)) return _tellLeft(channelId, joinId);

    if (stay.throughTunnel = _usesTunnel() ?? false) {
      // Closed by dropMedia, which may run while this opens.
      stay.closeTunnelVoice = _closeTunnelVoice;
      try {
        await _openTunnelVoice();
      } catch (_) {
        unawaited(stay.dropMedia());
        unawaited(_tellLeft(channelId, joinId));
        rethrow;
      }
      if (!_isCurrent(stay)) return _tellLeft(channelId, joinId);
    }

    late final ChatRoomMedia media;
    media = _newMedia((event) {
      if (_isCurrent(stay) && identical(stay.media, media)) {
        _onMediaEvent(stay, event);
      }
    });
    stay
      ..media = media
      ..identity = ChatRoomMember.identityOf(me, joinId)
      ..sendingUnder = version
      ..members = const []
      ..refused = const {}
      ..checked.clear();
    try {
      if (_interrupted) await media.setPaused(true);
      await media.connect(
        url: _resolveUrl(entry.url),
        token: entry.token,
        identity: stay.identity,
        keys: _keys.ringFor(
          crypto,
          channelId: channelId,
          userId: me,
          joinId: joinId,
        ),
        keyIndex: ChatCrypto.roomKeyIndex(version),
      );
    } catch (_) {
      if (identical(stay.media, media)) stay.dropMedia();
      unawaited(_tellLeft(channelId, joinId));
      rethrow;
    }
    // Left, or dropped again, while connecting.
    if (!_isCurrent(stay) || !identical(stay.media, media)) return;
    stay
      ..phase = ChatRoomPhase.inside
      ..canTalk = entry.canTalk
      ..wantsMicrophone =
          entry.canTalk && (rejoin ? stay.wantsMicrophone : !_muted)
      ..giveUp?.cancel()
      ..renew?.cancel()
      ..renew = Timer(VoiceRoomConfig.renewAfter, () => _rejoin(stay));
    if (entry.postMessage && stay.isDirect && !rejoin) {
      unawaited(_sayInVoice(stay, me));
    }
    await _setMembers(stay, entry.members);
    notifyListeners();
    // A key, or a way to the Quark, that changed on the way in.
    _followKey(stay);
    _onConnectionChanged();
    // Neither waits for the other: each may be asking for permission.
    unawaited(_applyCamera(stay));
    await _applyMicrophone(stay);
    unawaited(_followMicrophones(stay));
  }

  /// Tells the room this device is in it as `stay.joinId`, under [version] of
  /// the channel's key.
  Future<ChatRoomEntry> _announce(
    _Stay stay,
    int version, {
    required bool rejoin,
  }) {
    final crypto = _crypto();
    final identity = _identity();
    final me = _userId();
    final key = _channelKeys.keyFor(stay.channelId, version);
    if (crypto == null || identity == null || me == null || key == null) {
      throw StateError('chat is locked');
    }
    return _joinRoom(
      stay.channelId,
      joinId: stay.joinId!,
      announcement: crypto.sealRoomJoin(
        identity,
        key,
        channelId: stay.channelId,
        keyVersion: version,
        userId: me,
        joinId: stay.joinId!,
        joinedAt: _now(),
      ),
      rejoin: rejoin,
    );
  }

  void _onMediaEvent(_Stay stay, ChatRoomMediaEvent event) {
    switch (event) {
      case ChatRoomMediaDropped():
        unawaited(_rejoin(stay));
      case ChatRoomMediaRemoved():
        unawaited(_onRemoved(stay));
      case ChatRoomMediaTalkingAllowed(:final allowed):
        if (allowed == stay.canTalk) return;
        stay
          ..canTalk = allowed
          // Getting it back leaves you muted, with the camera off: nobody is
          // heard or seen by surprise.
          ..wantsMicrophone = false
          ..wantsCamera = false;
        unawaited(_applyMicrophone(stay));
        unawaited(_applyCamera(stay));
        notifyListeners();
      case ChatRoomMicrophonesChanged():
        unawaited(_followMicrophones(stay));
        unawaited(_readCameras(stay));
      case ChatRoomMediaHeard(:final talking, :final unreadable):
        if (setEquals(talking, stay.talking) &&
            setEquals(unreadable, stay.unreadable)) {
          return;
        }
        stay
          ..talking = talking
          ..unreadable = unreadable;
        // Whoever talked last stays, and one of several who do now.
        final now = [
          for (final m in stay.members)
            if (talking.contains(m.identity) && m.identity != stay.identity)
              m.userId,
        ];
        if (now.isNotEmpty && !now.contains(stay.lastTalking)) {
          stay.lastTalking = now.first;
        }
        notifyListeners();
      case ChatRoomMediaSeen(:final on, :final showing):
        if (setEquals(on, stay.camerasOn) &&
            setEquals(showing, stay.camerasShowing)) {
          return;
        }
        stay
          ..camerasOn = on
          ..camerasShowing = showing;
        notifyListeners();
      case ChatRoomCameraStopped():
        stay
          ..cameraOpen = false
          ..wantsCamera = false;
        _tell(stay, Errors.voiceRoomCameraStopped);
        notifyListeners();
    }
  }

  /// Makes the microphone match what [stay] wants, one change at a time.
  Future<void> _applyMicrophone(_Stay stay) async {
    if (stay.applyingMicrophone) return;
    stay.applyingMicrophone = true;
    try {
      while (_isCurrent(stay) &&
          stay.phase == ChatRoomPhase.inside &&
          (_wantsMicrophone(stay) != stay.microphoneOn ||
              stay.microphoneOpen && !stay.canTalk)) {
        final media = stay.media!;
        if (!stay.canTalk) {
          stay
            ..microphoneOn = false
            ..microphoneOpen = false;
          notifyListeners();
          await media.closeMicrophone();
          continue;
        }
        if (_wantsMicrophone(stay) && !stay.microphoneOpen) {
          try {
            await _openMicrophone(stay, media);
          } catch (e) {
            debugPrint('[chat_room_controller.dart] microphone: $e');
            if (!_isCurrent(stay) || !identical(media, stay.media)) continue;
            stay.wantsMicrophone = false;
            _notices.add(
              e is ChatRoomMicrophoneDenied
                  ? Errors.voiceRoomMicrophoneDenied(web: _isWeb)
                  : Errors.voiceRoomMicrophoneFailed,
            );
            continue;
          }
          if (!identical(media, stay.media)) continue;
          // A browser says what there is only now.
          unawaited(_followMicrophones(stay));
          // Muted, or stopped from talking, while it opened.
          continue;
        }
        stay.microphoneOn = _wantsMicrophone(stay);
        media.setMicrophoneOn(stay.microphoneOn);
        notifyListeners();
      }
    } finally {
      stay.applyingMicrophone = false;
    }
  }

  /// Gets back into [stay]'s room: after a drop, or to use a new `joinId`.
  Future<void> _rejoin(_Stay stay) async {
    if (!_isCurrent(stay) || stay.phase != ChatRoomPhase.inside) return;
    if (_leaveIfSlept(stay)) return;
    final run = ++stay.rejoins;
    stay
      ..phase = ChatRoomPhase.reconnecting
      ..dropMedia();
    Object? failure;
    stay.giveUp = Timer(
      VoiceRoomConfig.rejoinFor,
      () => _end(
        stay,
        notice: Errors.voiceRoomLost(
          failure,
          isBrowser: _isWeb,
          host: _resolveUrl('').host,
        ),
      ),
    );
    notifyListeners();
    // Dropping again right after getting back starts a run of its own.
    while (_isCurrent(stay) && run == stay.rejoins) {
      final least = VoiceRoomConfig.minRejoinWait;
      final spread = VoiceRoomConfig.maxRejoinWait - least;
      await Future<void>.delayed(least + spread * _random.nextDouble());
      if (!_isCurrent(stay) || _leaveIfSlept(stay)) return;
      try {
        if (await _isElsewhere(stay)) {
          return _end(stay, notice: Errors.voiceRoomJoinedElsewhere);
        }
        if (!_isCurrent(stay)) return;
        await _enter(stay, rejoin: true);
        if (stay.phase == ChatRoomPhase.inside) return;
      } on ChatRoomTakenOut {
        return _end(stay, notice: Errors.voiceRoomTakenOut);
      } on ApiException catch (e) {
        if (e.statusCode == 404) {
          return _end(stay, notice: Errors.voiceRoomRemoved);
        }
        failure = e;
      } catch (e) {
        debugPrint('[chat_room_controller.dart] rejoin ${stay.channelId}: $e');
        failure = e;
      }
    }
  }

  /// Whether this account is in a room under a stay that isn't [stay]'s: it
  /// joined from another device, which this one must not push out again.
  Future<bool> _isElsewhere(_Stay stay) async {
    final me = _userId();
    for (final room in await _fetchRooms() ?? const <ChatRoom>[]) {
      if (!room.userIds.contains(me)) continue;
      if (room.channelId != stay.channelId) return true;
      final members = await _fetchMembers(stay.channelId);
      return members.any(
        (m) => m.userId == me && !stay.joinIds.contains(m.identity),
      );
    }
    return false;
  }

  Future<void> _onRemoved(_Stay stay) async {
    var notice = Errors.voiceRoomRemoved;
    stay
      ..phase = ChatRoomPhase.reconnecting
      ..dropMedia();
    notifyListeners();
    try {
      if (await _isElsewhere(stay)) {
        notice = Errors.voiceRoomJoinedElsewhere;
      } else {
        // Without the right to be here this fails, and that was why.
        await _fetchMembers(stay.channelId);
        notice = Errors.voiceRoomTakenOut;
      }
    } catch (e) {
      debugPrint('[chat_room_controller.dart] removed: $e');
    }
    _end(stay, notice: notice);
  }

  /// Takes [members] as who is in [stay]'s room, and lets this device hear
  /// each one whose announcement checks out.
  Future<void> _setMembers(_Stay stay, List<ChatRoomMember> members) async {
    final media = stay.media;
    final crypto = _crypto();
    if (media == null || crypto == null) return;
    final run = ++stay.memberRuns;
    bool isLatest() =>
        _isCurrent(stay) &&
        identical(media, stay.media) &&
        run == stay.memberRuns;

    final here = {for (final m in members) m.identity};
    for (final gone in stay.checked.keys.toSet().difference(here)) {
      stay.checked.remove(gone);
      await media.removeKeys(gone);
    }
    final refused = <String>{};
    var tryAgain = false;
    for (final member in members) {
      if (!isLatest()) return;
      final id = member.identity;
      if (id == stay.identity) continue;
      if (!listEquals(stay.checked[id], member.announcement)) {
        try {
          await _keys.check(
            crypto,
            member,
            channelId: stay.channelId,
            now: _now(),
          );
        } catch (e) {
          debugPrint(
            '[chat_room_controller.dart] not playing ${member.userId}: $e',
          );
          if (!isLatest()) return;
          refused.add(id);
          tryAgain |= e is! RoomJoinException;
          if (stay.checked.remove(id) != null) await media.removeKeys(id);
          continue;
        }
        if (!isLatest()) return;
      }
      stay.checked[id] = member.announcement;
      await media.setKeys(
        id,
        _keys.ringFor(
          crypto,
          channelId: stay.channelId,
          userId: member.userId,
          joinId: member.joinId,
        ),
      );
    }
    if (!isLatest()) return;
    stay
      ..members = members
      ..refused = refused
      ..pins = _pinsOf(members)
      ..recheck?.cancel()
      ..recheck = tryAgain
          ? Timer(VoiceRoomConfig.maxRejoinWait, () => _readMembers(stay))
          : null;
    notifyListeners();
  }

  Map<int, Uint8List?> _pinsOf(List<ChatRoomMember> members) => {
    for (final m in members)
      m.userId: _trustStore.pinFor(m.userId)?.signPublicKey,
  };

  Future<void> _readMembers(_Stay stay) async {
    if (stay.phase != ChatRoomPhase.inside) return;
    final media = stay.media;
    final read = ++stay.memberReads;
    bool isLatest() =>
        _isCurrent(stay) &&
        identical(media, stay.media) &&
        read == stay.memberReads;
    try {
      final members = await _fetchMembers(stay.channelId);
      if (isLatest()) await _setMembers(stay, members);
    } catch (e) {
      debugPrint('[chat_room_controller.dart] members: $e');
      if (!isLatest()) return;
      stay
        ..recheck?.cancel()
        ..recheck = Timer(
          VoiceRoomConfig.readAgainAfter,
          () => _readMembers(stay),
        );
    }
  }

  void _onEvent(FileEvent event) {
    if (event.kind != 'chat_room_changed') return;
    final data = event.data;
    if (data is! Map<String, dynamic>) return;
    final room = ChatRoom.fromJson(data);
    // A list on its way was read before this.
    _roomReads++;
    if (room.userIds.isEmpty) {
      _rooms.remove(room.channelId);
    } else {
      _rooms[room.channelId] = room.userIds;
      unawaited(_learnNames(room.channelId));
    }
    notifyListeners();
    final stay = _stay;
    if (stay?.channelId == room.channelId) unawaited(_readMembers(stay!));
  }

  void _readAll() {
    unawaited(_readRooms());
    if (_stay case final stay?) unawaited(_readMembers(stay));
  }

  Future<void> _readRooms() async {
    _readAgain?.cancel();
    if (_account().$2 == null) return;
    // An event that arrives while the list is on its way makes the list old,
    // so it is read again.
    for (var tries = 0; tries < 3; tries++) {
      final read = ++_roomReads;
      final List<ChatRoom>? rooms;
      try {
        rooms = await _fetchRooms();
      } catch (e) {
        debugPrint('[chat_room_controller.dart] rooms: $e');
        // An older Quark has no such route.
        if (isDisposed || e is ApiException && e.statusCode == 404) return;
        break;
      }
      if (isDisposed) return;
      if (read != _roomReads) continue;
      _isOffered = rooms != null;
      _rooms
        ..clear()
        ..addEntries([
          for (final r in rooms ?? const <ChatRoom>[])
            MapEntry(r.channelId, r.userIds),
        ]);
      notifyListeners();
      _rooms.keys.forEach(_learnNames);
      return;
    }
    // Until then the app may show people who are gone (#6010).
    _readAgain?.cancel();
    _readAgain = Timer(VoiceRoomConfig.readAgainAfter, _readRooms);
  }

  void _onAccountChanged() {
    final account = _account();
    final stay = _stay;
    final changed = account != _signedIn;
    if (stay != null && (changed || _identity() == null)) {
      _end(stay);
      // The request would go to the wrong account or Quark after a change.
      if (!changed) unawaited(_tellLeft(stay.channelId, stay.joinId));
    }
    if (!changed) return;
    _signedIn = account;
    _roomReads++;
    _isOffered = false;
    _rooms.clear();
    _accounts.clear();
    notifyListeners();
    unawaited(_readRooms());
  }

  /// Someone's pinned key moved, so what was checked against the old one is
  /// checked again.
  void _onTrustChanged() {
    final stay = _stay;
    if (stay == null || stay.phase != ChatRoomPhase.inside) return;
    final pins = _pinsOf(stay.members);
    if (mapEquals(
      pins.map((id, key) => MapEntry(id, key?.join(','))),
      stay.pins.map((id, key) => MapEntry(id, key?.join(','))),
    )) {
      return;
    }
    stay
      ..pins = pins
      ..checked.clear();
    unawaited(_setMembers(stay, stay.members));
  }

  void _onKeysChanged() {
    final stay = _stay;
    if (stay == null || stay.phase != ChatRoomPhase.inside) return;
    // An older version that arrives late may open someone's announcement.
    if (stay.refused.isNotEmpty) unawaited(_setMembers(stay, stay.members));
    _followKey(stay);
  }

  /// Joins again once the Quark is reached another way: a phone that comes home
  /// keeps its tunnel, so its sound would never drop by itself.
  void _onConnectionChanged() {
    final stay = _stay;
    final usesTunnel = _usesTunnel();
    if (stay == null || usesTunnel == null) return;
    if (usesTunnel != stay.throughTunnel) unawaited(_rejoin(stay));
  }

  /// Moves to the channel's newest key once this account holds it.
  void _followKey(_Stay stay) {
    final crypto = _crypto();
    final me = _userId();
    if (!_isCurrent(stay) ||
        stay.phase != ChatRoomPhase.inside ||
        crypto == null ||
        me == null) {
      return;
    }
    final version = _channelKeys.currentVersion(stay.channelId);
    if (version <= stay.sendingUnder ||
        _channelKeys.keyFor(stay.channelId, version) == null) {
      return;
    }
    stay.sendingUnder = version;
    unawaited(_moveTo(stay, version, crypto, me));
  }

  Future<void> _moveTo(
    _Stay stay,
    int version,
    ChatCrypto crypto,
    int me,
  ) async {
    final media = stay.media!;
    try {
      await media.sendUnder(
        _keys.ringFor(
          crypto,
          channelId: stay.channelId,
          userId: me,
          joinId: stay.joinId!,
        ),
        ChatCrypto.roomKeyIndex(version),
      );
    } catch (e) {
      // Still sending under the old key, which someone removed may hold.
      debugPrint('[chat_room_controller.dart] new key: $e');
      if (_isCurrent(stay)) unawaited(_rejoin(stay));
      return;
    }
    // Everyone's new keys, and anyone whose announcement this version opens.
    if (_isCurrent(stay)) await _setMembers(stay, stay.members);
    // Whoever joins from now on holds only this version, so the announcement
    // has to move to it too.
    while (_isCurrent(stay) &&
        identical(media, stay.media) &&
        stay.sendingUnder == version) {
      try {
        await _announce(stay, version, rejoin: true);
        return;
      } on ChatRoomTakenOut {
        return _end(stay, notice: Errors.voiceRoomTakenOut);
      } catch (e) {
        debugPrint('[chat_room_controller.dart] announce again: $e');
        await Future<void>.delayed(VoiceRoomConfig.maxRejoinWait);
      }
    }
  }

  @override
  void dispose() {
    if (_stay case final stay?) {
      _stay = null;
      _soundClosed = stay.dropMedia();
      stay.giveUp?.cancel();
      stay.wakeCheck?.cancel();
      if (_started) _showOnDevice();
    }
    _readAgain?.cancel();
    if (_started) {
      _hidesNames.removeListener(_showOnDevice);
      _events?.cancel();
      _reconnects?.cancel();
      _accountChanges.removeListener(_onAccountChanged);
      _channelKeys.removeListener(_onKeysChanged);
      _trustStore.removeListener(_onTrustChanged);
      _connectionChanges.removeListener(_onConnectionChanged);
      _lifecycle?.dispose();
    }
    _notices.close();
    super.dispose();
  }
}

/// This device's time in one room, over however many `joinId`s it took.
class _Stay {
  _Stay(this.channelId, this.title, {required this.isDirect});

  final int channelId;
  final String title;

  /// Whether the room is a direct message's.
  final bool isDirect;
  ChatRoomPhase phase = ChatRoomPhase.joining;

  /// The current `joinId`, and the identities of every one so far.
  Uint8List? joinId;
  final Set<String> joinIds = {};
  String identity = '';

  ChatRoomMedia? media;

  /// Whether [media] reaches the Quark through the app's tunnel, and what
  /// closes the way opened for it there.
  bool throughTunnel = false;
  Future<void> Function()? closeTunnelVoice;

  /// The version of the channel's key this device sends under.
  int sendingUnder = 0;

  List<ChatRoomMember> members = const [];

  /// The announcement that passed for each identity with keys in [media].
  final Map<String, Uint8List> checked = {};

  /// The identities whose announcement didn't pass.
  Set<String> refused = const {};
  Map<int, Uint8List?> pins = const {};
  int memberReads = 0;
  int memberRuns = 0;
  int rejoins = 0;

  Set<String> talking = const {};
  Set<String> unreadable = const {};

  bool canTalk = false;
  bool wantsMicrophone = false;
  bool microphoneOpen = false;
  bool microphoneOn = false;
  bool applyingMicrophone = false;

  /// The microphones there are, and the one to use: null for the system's
  /// default. [microphoneUsed] is whether one was open during this stay.
  List<ChatRoomMicrophone> microphones = const [];
  String? microphoneId;
  bool microphoneUsed = false;

  /// Whether the camera should be on, which a rejoin keeps, and whether it is.
  bool wantsCamera = false;
  bool cameraOpen = false;
  bool applyingCamera = false;

  /// The cameras there are, and the one to use: null for the system's default.
  List<ChatRoomCamera> cameras = const [];
  String? cameraId;

  /// The identities whose camera is on, and those whose picture arrives.
  Set<String> camerasOn = const {};
  Set<String> camerasShowing = const {};

  /// The account that talked last, other than this one, and whether the small
  /// window was closed.
  int? lastTalking;
  bool windowClosed = false;
  Future<void> _microphoneTurn = Future.value();

  /// Runs [change] once every earlier change of which microphone is used is
  /// done. Muting doesn't wait for them.
  Future<void> inTurn(Future<void> Function() change) {
    final done = _microphoneTurn.then((_) => change());
    _microphoneTurn = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// Ends the rejoining, and the current `joinId`.
  Timer? giveUp;
  Timer? renew;

  /// When this computer was last seen awake. Null on a phone.
  DateTime? awakeAt;
  Timer? wakeCheck;

  /// Checks again someone whose keys couldn't be fetched.
  Timer? recheck;

  /// Closes the sound and everything that belonged to it.
  Future<void> dropMedia() {
    renew?.cancel();
    recheck?.cancel();
    final closed = media?.close() ?? Future<void>.value();
    media = null;
    unawaited(closeTunnelVoice?.call());
    closeTunnelVoice = null;
    microphoneOpen = false;
    microphoneOn = false;
    talking = const {};
    unreadable = const {};
    cameraOpen = false;
    camerasOn = const {};
    camerasShowing = const {};
    return closed;
  }
}
