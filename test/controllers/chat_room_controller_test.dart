import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/models/chat_room.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/chat_room_device.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/chat_room_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/voice_rooms.dart';
import 'package:quark/utils/yield_playback.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

const _me = 1;
const _ada = 2;
const _bob = 3;
const _kitchen = 7;
const _garage = 8;

/// The opened keys of each channel, as `ChatChannelKeysController` holds them.
class _FakeChannelKeys extends ChangeNotifier
    implements ChatChannelKeysController {
  final Map<(int, int), SecureKey> keys = {};
  final Map<int, int> current = {};
  bool waiting = false;
  Object? fails;

  void grant(int channelId, int version, SecureKey key) {
    keys[(channelId, version)] = key;
    current[channelId] = version;
    notifyListeners();
  }

  @override
  Future<bool> ensureKeys(int channelId) async {
    if (fails case final e?) throw e;
    return waiting;
  }

  @override
  int currentVersion(int channelId) => current[channelId] ?? 0;

  @override
  SecureKey? keyFor(int channelId, int version) => keys[(channelId, version)];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A sound engine that notes what it is told.
class _FakeMedia implements ChatRoomMedia {
  _FakeMedia(this.emit);

  final void Function(ChatRoomMediaEvent event) emit;

  /// What each kind of call throws, when set.
  static Object? connectFails;
  static Object? microphoneFails;

  /// The microphones plugged in, which of them are Bluetooth headsets, and
  /// those of them that won't open.
  static List<String> plugged = [];
  static final Set<String> bluetooth = {};
  static final Set<String?> broken = {};

  /// Holds a switch back until it completes, when set.
  static Completer<void>? switching;

  /// Runs while connecting, when set.
  static void Function()? onConnect;

  Uri? url;
  String? token;
  String? identity;
  ChatRoomKeyRing sending = {};
  int? keyIndex;

  /// Everyone being played, by identity.
  final Map<String, ChatRoomKeyRing> playing = {};
  int opened = 0;
  bool microphoneOpen = false;
  bool microphoneOn = false;
  bool closed = false;
  bool paused = false;

  @override
  Future<void> setPaused(bool paused) async => this.paused = paused;

  @override
  Future<void> connect({
    required Uri url,
    required String token,
    required String identity,
    required ChatRoomKeyRing keys,
    required int keyIndex,
  }) async {
    if (connectFails case final e?) throw e;
    onConnect?.call();
    this.url = url;
    this.token = token;
    this.identity = identity;
    sending = keys;
    this.keyIndex = keyIndex;
  }

  @override
  Future<void> setKeys(String identity, ChatRoomKeyRing keys) async =>
      playing[identity] = keys;

  @override
  Future<void> removeKeys(String identity) async => playing.remove(identity);

  @override
  Future<void> sendUnder(ChatRoomKeyRing keys, int keyIndex) async {
    sending = keys;
    this.keyIndex = keyIndex;
  }

  /// Whether the Quark carries cameras, the ones there are, and what opening
  /// each throws, `null` for the system's default.
  static bool carriesCameras = true;
  static List<ChatRoomCamera> cameraList = const [];
  static final Map<String?, Object> cameraFails = {};

  /// Holds an opening back until it completes, when set.
  static Completer<void>? cameraOpening;

  /// Every camera opened or moved to, and whether one is on.
  final List<String?> filmed = [];
  bool cameraOn = false;

  @override
  bool get allowsCamera => carriesCameras;

  @override
  String? cameraId;

  @override
  Future<List<ChatRoomCamera>> cameras() async => cameraList;

  @override
  Future<void> openCamera([String? id]) async {
    if (cameraOn) throw StateError('the camera is on already');
    filmed.add(id);
    await cameraOpening?.future;
    if (cameraFails[id] case final e?) throw e;
    cameraOn = true;
    cameraId = id ?? cameraList.firstOrNull?.id;
  }

  @override
  Future<void> useCamera(String id) async {
    if (!cameraOn) throw StateError('the camera is off');
    filmed.add(id);
    if (cameraFails[id] case final e?) throw e;
    cameraId = id;
  }

  @override
  Future<void> closeCamera() async => cameraOn = false;

  @override
  Widget? pictureOf(String identity) => Text(identity);

  @override
  Future<void> openMicrophone([String? id]) async {
    opened++;
    if (microphoneFails case final e?) throw e;
    _find(id);
    microphoneOpen = true;
    microphone = id;
  }

  /// The one in use, and every switch asked for.
  String? microphone;
  final List<String?> switches = [];

  void _find(String? id) {
    if (broken.contains(id) || id != null && !plugged.contains(id)) {
      throw StateError('no microphone $id');
    }
  }

  @override
  Future<List<ChatRoomMicrophone>> microphones() async => [
    for (final id in plugged)
      ChatRoomMicrophone(
        id: id,
        name: 'The $id',
        isBluetooth: bluetooth.contains(id),
      ),
  ];

  @override
  Future<void> useMicrophone(String? id) async {
    if (!microphoneOpen) throw StateError('the microphone is closed');
    switches.add(id);
    await switching?.future;
    _find(id);
    microphone = id;
  }

  @override
  void setMicrophoneOn(bool on) {
    if (!microphoneOpen) throw StateError('the microphone is closed');
    microphoneOn = on;
  }

  @override
  Future<void> closeMicrophone() async => microphoneOpen = microphoneOn = false;

  @override
  Future<void> close() async => closed = true;
}

/// A phone or computer that notes what it is told.
class _FakeDevice implements ChatRoomDevice {
  _FakeDevice(this.emit);

  final void Function(ChatRoomDeviceEvent event) emit;

  /// What it was last told, null once the room was left.
  ChatRoomStatus? status;
  final List<ChatRoomStatus?> told = [];

  @override
  Future<void> show(ChatRoomStatus status) async =>
      told.add(this.status = status);

  @override
  Future<void> leave({required Future<void> soundClosed}) async {
    await soundClosed;
    told.add(status = null);
  }
}

/// The rooms of a Quark, and one device of [_me] on it.
class _World {
  _World(
    this.crypto, {
    this.enabled = true,
    this.isWeb = false,
    this.origin = 'https://fake.local',
  }) {
    for (final id in [_me, _ada, _bob]) {
      identities[id] = crypto.generateIdentity();
    }
    for (final channel in [_kitchen, _garage]) {
      channelKeys.grant(channel, 1, key(channel, 1));
    }
  }

  final ChatCrypto crypto;
  final bool enabled;
  final bool isWeb;
  final String origin;
  final Map<int, ChatIdentity> identities = {};
  final channelKeys = _FakeChannelKeys();
  final account = ValueNotifier<String?>('session');
  bool locked = false;
  final hidesNames = ValueNotifier(false);
  DateTime Function() now = DateTime.now;
  _FakeDevice? _device;
  _FakeDevice get device => _device!;
  final events = StreamController<FileEvent>.broadcast(sync: true);
  final reconnects = StreamController<void>.broadcast(sync: true);
  final trust = ChatIdentityTrustStore(
    persist: false,
    activeHost: () => 'fake.local',
    selfUserId: () => _me,
  );

  /// Who the Quark says is in each room.
  final Map<int, List<ChatRoomMember>> rooms = {};

  /// The signing keys the Quark serves in place of the real ones.
  final Map<int, Uint8List> forged = {};

  /// How this device reaches the Quark, and what it did to the tunnel's voice
  /// port. `connected` marks a sound engine made on it.
  bool? usesTunnel = false;
  final connection = ValueNotifier(0);
  Object? tunnelFails;
  final List<String> tunnel = [];

  /// Has the Quark reached another way, or not at all for null.
  void moveTo({required bool? tunnel}) {
    usesTunnel = tunnel;
    connection.value++;
  }

  bool canTalk = true;

  /// Whether the Quark asks for the "in voice" message, and each one posted.
  bool asksForMessage = false;
  Object? postFails;
  final List<(int, int, Uint8List)> posts = [];

  /// The text of each of [posts], opened as a member's app does.
  List<String> get posted => [
    for (final (channel, version, sealed) in posts)
      utf8.decode(
        crypto.decrypt(
          sealed,
          key(channel, version),
          additionalData: crypto.messageAad(
            channelId: channel,
            keyVersion: version,
          ),
        ),
      ),
  ];
  Object? joinFails;
  Object? roomsFail;
  Object? membersFail;

  /// Holds back who is in a room, as read when asked, until it completes.
  Completer<void>? membersWait;

  /// The Quark says it has no voice rooms (#5970).
  bool roomsOff = false;
  final List<({int channel, Uint8List joinId, Uint8List sealed, bool rejoin})>
  joins = [];
  final List<(int, Uint8List)> leaves = [];
  final List<(int, int, Uint8List)> removed = [];
  int requests = 0;
  int memberReads = 0;
  final List<_FakeMedia> media = [];
  final List<String> notices = [];

  static Uint8List _seed(int channel, int version) => Uint8List(32)
    ..[0] = channel
    ..[1] = version;

  SecureKey key(int channel, int version) =>
      crypto.channelKeyFromBytes(_seed(channel, version));

  late final ChatRoomController controller = ChatRoomController(
    enabled: enabled,
    isWeb: isWeb,
    newMedia: (onEvent) {
      if (usesTunnel ?? false) tunnel.add('connected');
      final made = _FakeMedia(onEvent);
      media.add(made);
      return made;
    },
    newDevice: (onEvent) => _device = _FakeDevice(onEvent),
    hidesNames: hidesNames,
    now: () => now(),
    fetchRooms: () async {
      requests++;
      if (roomsFail case final e?) throw e;
      if (roomsOff) return null;
      return [
        for (final MapEntry(:key, :value) in rooms.entries)
          ChatRoom(channelId: key, userIds: [for (final m in value) m.userId]),
      ];
    },
    fetchMembers: (channelId) async {
      requests++;
      final members = [...?rooms[channelId]];
      await membersWait?.future;
      if (membersFail case final e?) throw e;
      return members;
    },
    joinRoom:
        (
          channelId, {
          required joinId,
          required announcement,
          required rejoin,
        }) async {
          requests++;
          joins.add((
            channel: channelId,
            joinId: joinId,
            sealed: announcement,
            rejoin: rejoin,
          ));
          if (joinFails case final e?) throw e;
          put(
            channelId,
            ChatRoomMember(
              userId: _me,
              joinId: joinId,
              announcement: announcement,
            ),
          );
          return ChatRoomEntry(
            members: [...rooms[channelId]!],
            canTalk: canTalk,
            url: '/api/v1/chat/rooms/signal/',
            token: 'room-token',
            postMessage: asksForMessage,
          );
        },
    leaveRoom: (channelId, joinId) async {
      requests++;
      leaves.add((channelId, joinId));
      rooms[channelId]?.removeWhere((m) => listEquals(m.joinId, joinId));
    },
    removeFromRoom: (channelId, {required userId, required joinId}) async =>
        removed.add((channelId, userId, joinId)),
    postMessage: (channelId, version, ciphertext) async {
      if (postFails case final e?) throw e;
      posts.add((channelId, version, ciphertext));
      return ChatMessage(
        id: posts.length,
        channelId: channelId,
        authorId: _me,
        keyVersion: version,
        ciphertext: ciphertext,
        createdAt: DateTime.now(),
      );
    },
    fetchPublicKeys: (userId) async => ChatPublicKeys(
      boxPublicKey: Uint8List(32),
      signPublicKey: forged[userId] ?? identities[userId]!.sign.publicKey,
    ),
    listMembers: (channelId) async {
      memberReads++;
      return const [
        ChatMember(name: 'me', permissions: {}, userId: _me),
        ChatMember(
          name: 'ada',
          permissions: {},
          userId: _ada,
          avatarUpdatedAt: 5,
        ),
        // Bob is in the channel through a group.
        ChatMember(
          name: 'family',
          permissions: {},
          groupId: 9,
          users: [ChatMemberUser(id: _bob, username: 'bob')],
        ),
      ];
    },
    nicknames: () =>
        ChatNicknames([(userId: _ada, username: 'ada', nickname: 'Ada L.')]),
    channelKeys: channelKeys,
    trustStore: trust,
    identity: () => locked ? null : identities[_me],
    crypto: () => crypto,
    userId: () => _me,
    account: () => ('fake.local', account.value),
    accountChanges: account,
    usesTunnel: () => usesTunnel,
    connectionChanges: connection,
    openTunnelVoice: () async {
      tunnel.add('open');
      if (tunnelFails case final e?) throw e;
    },
    closeTunnelVoice: () async => tunnel.add('close'),
    resolveUrl: (path) => Uri.parse(origin).resolve(path),
  )..notices.listen(notices.add);

  void put(int channelId, ChatRoomMember member) => (rooms[channelId] ??= [])
    ..removeWhere((m) => m.userId == member.userId)
    ..add(member);

  /// Has [userId]'s own app join [channelId], sealing under [version].
  ChatRoomMember arrive(
    int userId, {
    int channelId = _kitchen,
    int version = 1,
    Uint8List? joinId,
    int? signer,
    DateTime? joinedAt,
  }) {
    final id = joinId ?? crypto.newJoinId();
    final channelKey = key(channelId, version);
    final member = ChatRoomMember(
      userId: userId,
      joinId: id,
      announcement: crypto.sealRoomJoin(
        identities[signer ?? userId]!,
        channelKey,
        channelId: channelId,
        keyVersion: version,
        userId: userId,
        joinId: id,
        joinedAt: joinedAt ?? DateTime.now(),
      ),
    );
    channelKey.dispose();
    put(channelId, member);
    return member;
  }

  /// Sends `chat_room_changed` for [channelId] as it now is.
  void announce(int channelId) => events.add(
    FileEvent(
      kind: 'chat_room_changed',
      path: '',
      data: {
        'channelId': channelId,
        'userIds': [for (final m in rooms[channelId] ?? const []) m.userId],
      },
    ),
  );

  Uint8List frameKey(ChatRoomMember member, int version) {
    final channelKey = key(_kitchen, version);
    final derived = crypto.roomFrameKey(
      channelKey,
      channelId: _kitchen,
      version: version,
      userId: member.userId,
      joinId: member.joinId,
    );
    final bytes = derived.extractBytes();
    derived.dispose();
    channelKey.dispose();
    return bytes;
  }

  Iterable<int> get unheard =>
      controller.people.where((p) => p.isUnheard).map((p) => p.userId);
}

ChatChannel _channel(
  int id, {
  bool anonymous = false,
  bool canRead = true,
  bool isDirect = false,
}) => ChatChannel(
  id: id,
  name: 'c$id',
  kind: isDirect ? ChatChannel.directKind : 'channel',
  anonymous: anonymous,
  permissions: {if (canRead) ChatPermission.readMessages},
);

/// Joining, talking and rejoining a voice room (#5939), with the sound engine
/// faked and the encryption real.
void main() {
  late ChatCrypto crypto;
  setUpAll(() async => crypto = await ChatCrypto.load());

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _FakeMedia.connectFails = null;
    _FakeMedia.microphoneFails = null;
    _FakeMedia.plugged = [];
    _FakeMedia.bluetooth.clear();
    _FakeMedia.broken.clear();
    _FakeMedia.switching = null;
    _FakeMedia.onConnect = null;
    _FakeMedia.carriesCameras = true;
    _FakeMedia.cameraList = const [];
    _FakeMedia.cameraFails.clear();
    _FakeMedia.cameraOpening = null;
  });

  Future<_World> start(
    WidgetTester tester, {
    bool enabled = true,
    bool isWeb = false,
    String origin = 'https://fake.local',
  }) async {
    final world = _World(
      crypto,
      enabled: enabled,
      isWeb: isWeb,
      origin: origin,
    );
    addTearDown(world.controller.dispose);
    world.controller.start(
      events: world.events.stream,
      reconnects: world.reconnects.stream,
    );
    await tester.pump();
    return world;
  }

  Future<_World> inside(WidgetTester tester, {bool canTalk = true}) async {
    final world = await start(tester);
    world.canTalk = canTalk;
    await world.controller.join(_channel(_kitchen), title: 'Kitchen');
    await tester.pump();
    expect(world.controller.phase, ChatRoomPhase.inside);
    return world;
  }

  /// Longer than any one wait before a try at rejoining.
  Future<void> waitForRejoin(WidgetTester tester) async {
    await tester.pump(VoiceRoomConfig.maxRejoinWait);
    await tester.pump();
  }

  testWidgets('with voice rooms off, nothing is asked and join does nothing', (
    tester,
  ) async {
    expect(voiceRoomsEnabled, isTrue, reason: 'on everywhere');

    final world = await start(tester, enabled: false);
    world.arrive(_ada);
    world.announce(_kitchen);
    world.reconnects.add(null);
    await world.controller.join(_channel(_kitchen), title: 'Kitchen');

    expect(world.requests, 0);
    expect(world.controller.rooms, isEmpty);
    expect(world.controller.isOffered, isFalse);
    expect(world.controller.phase, ChatRoomPhase.out);
  });

  testWidgets('a browser that can\'t join says why and never asks to', (
    tester,
  ) async {
    final notices = <String>[];
    final controller = ChatRoomController(
      unavailableReason: () => Errors.voiceRoomBrowserCantEncrypt,
      newMedia: (_) => fail('joined without encryption'),
      joinRoom:
          (_, {required joinId, required announcement, required rejoin}) =>
              fail('asked the Quark to join'),
    );
    addTearDown(controller.dispose);
    controller.notices.listen(notices.add);
    await controller.join(_channel(_kitchen), title: 'Kitchen');
    await tester.pump();
    expect(controller.phase, ChatRoomPhase.out);
    expect(notices, [Errors.voiceRoomBrowserCantEncrypt]);
  });

  test('a browser needs a secure page, and then encryption', () {
    String? problem({required bool isSecure, required bool canEncrypt}) =>
        voiceRoomBrowserProblem(isSecure: isSecure, canEncrypt: canEncrypt);
    expect(problem(isSecure: true, canEncrypt: true), isNull);
    expect(
      problem(isSecure: true, canEncrypt: false),
      Errors.voiceRoomBrowserCantEncrypt,
    );
    for (final canEncrypt in [true, false]) {
      expect(
        problem(isSecure: false, canEncrypt: canEncrypt),
        Errors.voiceRoomNeedsApp,
      );
    }
  });

  testWidgets(
    'a browser that cannot reach sound tailors advice to local vs away (#5984)',
    (tester) async {
      _FakeMedia.connectFails = const ChatRoomUnreachable();
      final homeBrowser = await start(
        tester,
        isWeb: true,
        origin: 'https://fake.local',
      );
      await homeBrowser.controller.join(_channel(_kitchen), title: 'Kitchen');
      await tester.pump();
      expect(homeBrowser.controller.phase, ChatRoomPhase.out);
      expect(homeBrowser.notices, [
        Errors.voiceRoomUnreachable(isBrowser: true, atHome: true),
      ]);

      final awayBrowser = await start(
        tester,
        isWeb: true,
        origin: 'https://quark.example.com',
      );
      await awayBrowser.controller.join(_channel(_kitchen), title: 'Kitchen');
      await tester.pump();
      expect(awayBrowser.controller.phase, ChatRoomPhase.out);
      expect(awayBrowser.notices, [
        Errors.voiceRoomUnreachable(isBrowser: true, atHome: false),
      ]);

      // After connecting away from home, a drop whose rejoin keeps hitting
      // ChatRoomUnreachable carries the away-from-home advice when giving up.
      awayBrowser.notices.clear();
      _FakeMedia.connectFails = null;
      await awayBrowser.controller.join(_channel(_kitchen), title: 'Kitchen');
      await tester.pump();
      expect(awayBrowser.controller.phase, ChatRoomPhase.inside);

      _FakeMedia.connectFails = const ChatRoomUnreachable();
      awayBrowser.media.last.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      await tester.pump(VoiceRoomConfig.rejoinFor);
      expect(awayBrowser.controller.phase, ChatRoomPhase.out);
      expect(awayBrowser.notices, [
        Errors.voiceRoomLost(
          const ChatRoomUnreachable(),
          isBrowser: true,
          host: 'quark.example.com',
        ),
      ]);
    },
  );

  testWidgets('rooms are offered only where the Quark has them', (
    tester,
  ) async {
    final world = _World(crypto)
      ..roomsFail = const ApiException(404, 'fetch voice rooms');
    addTearDown(world.controller.dispose);
    world.controller.start(
      events: world.events.stream,
      reconnects: world.reconnects.stream,
    );
    await tester.pump();
    expect(world.controller.isOffered, isFalse, reason: 'an older Quark');

    // Updated, it restarts, which the app sees as a reconnect.
    world.roomsFail = null;
    world.reconnects.add(null);
    await tester.pump();
    expect(world.controller.isOffered, isTrue);

    // #5970: one that runs as several instances says it has none.
    world.roomsOff = true;
    world.reconnects.add(null);
    await tester.pump();
    expect(world.controller.isOffered, isFalse);
    world.roomsOff = false;
    world.reconnects.add(null);
    await tester.pump();
    expect(world.controller.isOffered, isTrue);

    // The next Quark may be older again.
    world.roomsFail = const ApiException(404, 'fetch voice rooms');
    world.account.value = 'another session';
    await tester.pump();
    expect(world.controller.isOffered, isFalse);
  });

  testWidgets('rooms are read at the start and after a reconnect, and follow '
      'chat_room_changed', (tester) async {
    final world = _World(crypto);
    addTearDown(world.controller.dispose);
    world.arrive(_ada);
    world.controller.start(
      events: world.events.stream,
      reconnects: world.reconnects.stream,
    );
    await tester.pump();
    expect(world.controller.peopleIn(_kitchen), [_ada]);

    world
      ..arrive(_bob)
      ..announce(_kitchen);
    expect(world.controller.peopleIn(_kitchen), [_ada, _bob]);

    world.rooms
      ..clear()
      ..[_garage] = [world.arrive(_bob, channelId: _garage)];
    world.reconnects.add(null);
    await tester.pump();
    expect(world.controller.rooms, {
      _garage: [_bob],
    });

    world.rooms[_garage] = [];
    world.announce(_garage);
    expect(world.controller.rooms, isEmpty);
  });

  testWidgets('a list that couldn\'t be read is read again', (tester) async {
    final world = await start(tester);
    world.arrive(_ada);
    world.announce(_kitchen);
    expect(world.controller.peopleIn(_kitchen), [_ada]);

    // The Quark restarts, which empties its rooms, and isn't up yet.
    world.rooms.clear();
    world.roomsFail = const ApiException(503, 'fetch voice rooms');
    world.reconnects.add(null);
    await tester.pump();
    await tester.pump(VoiceRoomConfig.readAgainAfter);
    expect(world.controller.peopleIn(_kitchen), [_ada], reason: 'still down');

    world.roomsFail = null;
    await tester.pump(VoiceRoomConfig.readAgainAfter);
    expect(world.controller.rooms, isEmpty);

    final requests = world.requests;
    await tester.pump(VoiceRoomConfig.readAgainAfter * 3);
    expect(world.requests, requests, reason: 'read, so not asked again');
  });

  testWidgets('a Quark without voice rooms isn\'t asked again', (tester) async {
    final world = _World(crypto)
      ..roomsFail = const ApiException(404, 'fetch voice rooms');
    addTearDown(world.controller.dispose);
    world.controller.start(
      events: world.events.stream,
      reconnects: world.reconnects.stream,
    );
    await tester.pump(VoiceRoomConfig.readAgainAfter * 3);
    expect(world.requests, 1);
  });

  testWidgets('who is in your room is read again after a failed read, and an '
      'answer that comes late is dropped', (tester) async {
    final world = await inside(tester);
    Iterable<int> people() => world.controller.people.map((p) => p.userId);
    world.arrive(_ada);
    world.announce(_kitchen);
    await tester.pumpAndSettle();
    expect(people(), [_me, _ada]);

    world.rooms[_kitchen]!.removeWhere((m) => m.userId == _ada);
    world.membersFail = const ApiException(503, 'fetch voice room');
    world.announce(_kitchen);
    await tester.pump();
    expect(people(), [_me, _ada]);
    world.membersFail = null;
    await tester.pump(VoiceRoomConfig.readAgainAfter);
    await tester.pump();
    expect(people(), [_me]);

    // Bob comes, and goes before the app has heard that he was there.
    final late = world.membersWait = Completer();
    world.arrive(_bob);
    world.announce(_kitchen);
    world.membersWait = null;
    world.rooms[_kitchen]!.removeWhere((m) => m.userId == _bob);
    world.announce(_kitchen);
    await tester.pump();
    late.complete();
    await tester.pump();
    expect(people(), [_me]);
    await world.controller.leave();
  });

  group('joining', () {
    testWidgets('announces a sealed joinId, connects, and opens the '
        'microphone', (tester) async {
      final world = await start(tester);
      final phases = <ChatRoomPhase>[];
      world.controller.addListener(() => phases.add(world.controller.phase));

      await world.controller.join(_channel(_kitchen), title: 'Kitchen');

      expect(phases.first, ChatRoomPhase.joining);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.controller.channelId, _kitchen);
      expect(world.controller.title, 'Kitchen');
      final join = world.joins.single;
      expect(join.rejoin, isFalse);
      final channelKey = world.key(_kitchen, 1);
      expect(
        crypto.openRoomJoin(
          join.sealed,
          channelKey,
          channelId: _kitchen,
          keyVersion: 1,
          userId: _me,
          signPublicKey: world.identities[_me]!.sign.publicKey,
          pinnedSignPublicKey: world.identities[_me]!.sign.publicKey,
        ),
        join.joinId,
      );
      channelKey.dispose();

      final media = world.media.single;
      expect('${media.url}', 'https://fake.local/api/v1/chat/rooms/signal/');
      expect(media.token, 'room-token');
      expect(media.identity, ChatRoomMember.identityOf(_me, join.joinId));
      expect(media.sending, {
        1: world.frameKey(world.rooms[_kitchen]!.last, 1),
      });
      expect(media.keyIndex, 1);
      expect(media.microphoneOn, isTrue);
      expect(world.controller.isMuted, isFalse);
      expect(world.controller.people.map((p) => p.userId), [_me]);
    });

    testWidgets('an anonymous channel, or one this account can\'t read, has no '
        'room', (tester) async {
      final world = await start(tester);
      final before = world.requests;
      await world.controller.join(
        _channel(_kitchen, anonymous: true),
        title: '',
      );
      await world.controller.join(
        _channel(_kitchen, canRead: false),
        title: '',
      );
      expect(world.requests, before);
      expect(world.controller.phase, ChatRoomPhase.out);
    });

    testWidgets('a refusal says why and leaves you out', (tester) async {
      final world = await start(tester);
      world.joinFails = const MessageException('this voice room is full');
      await world.controller.join(_channel(_kitchen), title: '');
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.notices.single.toLowerCase(), contains('is full'));
      expect(world.media, isEmpty);
    });

    testWidgets('waits for no key: without one you are told', (tester) async {
      final world = await start(tester);
      world.channelKeys.waiting = true;
      await world.controller.join(_channel(_kitchen), title: '');
      await tester.pump();
      expect(world.joins, isEmpty);
      expect(world.notices, [Errors.voiceRoomWaitingForKey]);
    });

    testWidgets('sound that doesn\'t connect gives the place back', (
      tester,
    ) async {
      final world = await start(tester);
      _FakeMedia.connectFails = Exception('no route');
      await world.controller.join(_channel(_kitchen), title: '');
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.media.single.closed, isTrue);
      expect(world.leaves.single.$2, world.joins.single.joinId);
      expect(world.notices, hasLength(1));
    });

    testWidgets('leaving while joining gives the place back', (tester) async {
      final world = await start(tester);
      final joining = world.controller.join(_channel(_kitchen), title: '');
      await world.controller.leave();
      await joining;
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.rooms[_kitchen] ?? const [], isEmpty);
      expect(world.media.every((m) => m.closed), isTrue);
    });
  });

  group('the microphone', () {
    testWidgets('mutes, and starts as it was last left', (tester) async {
      final world = await inside(tester);
      await world.controller.setMuted(true);
      expect(world.media.single.microphoneOn, isFalse);
      expect(world.controller.isMuted, isTrue);

      await world.controller.leave();
      await world.controller.join(_channel(_kitchen), title: '');
      expect(world.controller.isMuted, isTrue);
      expect(world.media.last.opened, 0, reason: 'not even asked for');

      await world.controller.setMuted(false);
      expect(world.media.last.microphoneOn, isTrue);
    });

    testWidgets('refused by the system, you listen and are told why', (
      tester,
    ) async {
      _FakeMedia.microphoneFails = const ChatRoomMicrophoneDenied();
      final world = await inside(tester);
      expect(world.controller.isMuted, isTrue);
      expect(world.controller.canTalk, isTrue);
      expect(world.notices, [Errors.voiceRoomMicrophoneDenied(web: false)]);

      _FakeMedia.microphoneFails = null;
      await world.controller.setMuted(false);
      expect(world.controller.isMuted, isFalse);
    });

    testWidgets('that never gets encrypted stays off', (tester) async {
      _FakeMedia.microphoneFails = TimeoutException('cryptor');
      final world = await inside(tester);
      expect(world.controller.isMuted, isTrue);
      expect(world.media.single.microphoneOn, isFalse);
      expect(world.notices, [Errors.voiceRoomMicrophoneFailed]);
    });

    testWidgets('is never opened by someone who may only listen', (
      tester,
    ) async {
      final world = await inside(tester, canTalk: false);
      await world.controller.setMuted(false);
      expect(world.controller.canTalk, isFalse);
      expect(world.media.single.opened, 0);
    });

    testWidgets(
      'closes when you lose the right to talk, and comes back muted',
      (tester) async {
        final world = await inside(tester);
        final media = world.media.single;

        media.emit(const ChatRoomMediaTalkingAllowed(allowed: false));
        await tester.pump();
        expect(world.controller.canTalk, isFalse);
        expect(world.controller.phase, ChatRoomPhase.inside);
        expect(media.microphoneOpen, isFalse);

        media.emit(const ChatRoomMediaTalkingAllowed(allowed: true));
        await tester.pump();
        expect(world.controller.canTalk, isTrue);
        expect(world.controller.isMuted, isTrue);
        expect(media.microphoneOpen, isFalse);
      },
    );
  });

  group('choosing the microphone', () {
    /// In the room with [plugged], and [chosen] picked.
    Future<_World> choosing(
      WidgetTester tester, {
      List<String> plugged = const ['usb', 'cam'],
      String? chosen,
    }) async {
      _FakeMedia.plugged = plugged;
      final world = await inside(tester);
      if (chosen != null) await world.controller.chooseMicrophone(chosen);
      return world;
    }

    Future<void> plug(
      WidgetTester tester,
      _World world,
      List<String> plugged,
    ) async {
      _FakeMedia.plugged = plugged;
      world.media.last.emit(const ChatRoomMicrophonesChanged());
      await tester.pump();
    }

    List<String> listed(_World world) => [
      for (final m in world.controller.microphones) m.id,
    ];

    testWidgets('starts on the system\'s default and switches in the room', (
      tester,
    ) async {
      final world = await choosing(tester);
      expect(listed(world), ['usb', 'cam']);
      expect(world.controller.microphones.first.name, 'The usb');
      expect(world.controller.microphoneId, isNull);

      await world.controller.chooseMicrophone('cam');
      expect(world.controller.microphoneId, 'cam');
      expect(world.media.single.microphone, 'cam');
      expect(world.media.single.opened, 1, reason: 'never closed');
      expect(world.controller.isMuted, isFalse);

      await world.controller.chooseMicrophone(null);
      expect(world.controller.microphoneId, isNull);
      expect(world.media.single.microphone, isNull);
      expect(world.notices, isEmpty);
    });

    testWidgets('offers nothing with one, or to someone who only listens', (
      tester,
    ) async {
      final world = await choosing(tester, plugged: ['usb']);
      expect(listed(world), isEmpty);
      await plug(tester, world, ['usb', 'cam']);
      expect(listed(world), ['usb', 'cam']);
      world.media.single.emit(
        const ChatRoomMediaTalkingAllowed(allowed: false),
      );
      await tester.pump();
      expect(listed(world), isEmpty);
    });

    testWidgets('a muted one stays muted, and muting never waits', (
      tester,
    ) async {
      final world = await choosing(tester);
      final media = world.media.single;
      await world.controller.setMuted(true);
      await world.controller.chooseMicrophone('usb');
      expect(media.microphoneOn, isFalse);
      expect(world.controller.isMuted, isTrue);

      await world.controller.setMuted(false);
      _FakeMedia.switching = Completer();
      final switched = world.controller.chooseMicrophone('cam');
      await tester.pump();
      await world.controller.setMuted(true);
      expect(media.microphoneOn, isFalse);
      _FakeMedia.switching!.complete();
      await switched;
      expect(media.microphone, 'cam');
      expect(media.microphoneOn, isFalse);
    });

    testWidgets('one chosen while muted opens later', (tester) async {
      SharedPreferences.setMockInitialValues({'chat_room_muted': true});
      final world = await choosing(tester, chosen: 'cam');
      expect(world.controller.microphoneId, 'cam');
      expect(world.media.single.opened, 0);
      await world.controller.setMuted(false);
      expect(world.media.single.microphone, 'cam');
    });

    testWidgets('is remembered after a restart', (tester) async {
      final world = await choosing(tester, chosen: 'cam');
      await world.controller.leave();

      final restarted = await inside(tester);
      expect(restarted.controller.microphoneId, 'cam');
      expect(restarted.media.single.microphone, 'cam');
      await restarted.controller.chooseMicrophone(null);
      await restarted.controller.leave();

      expect((await inside(tester)).controller.microphoneId, isNull);
    });

    for (final muted in [false, true]) {
      testWidgets('a remembered one that isn\'t there gives way to the default '
          '(${muted ? 'muted' : 'talking'})', (tester) async {
        SharedPreferences.setMockInitialValues({
          'chat_room_microphone': 'gone',
          'chat_room_muted': muted,
        });
        final world = await choosing(tester);
        expect(world.controller.microphoneId, isNull);
        expect(world.controller.isMuted, muted);
        expect(world.notices, isEmpty);

        // Back another day, it is used again.
        await world.controller.leave();
        _FakeMedia.plugged = ['usb', 'gone'];
        await world.controller.join(_channel(_kitchen), title: '');
        expect(world.controller.microphoneId, 'gone');
      });
    }

    testWidgets('a remembered one that won\'t open says so', (tester) async {
      SharedPreferences.setMockInitialValues({'chat_room_microphone': 'cam'});
      _FakeMedia.broken.add('cam');
      final world = await choosing(tester);
      expect(world.controller.microphoneId, isNull);
      expect(world.controller.isMuted, isFalse);
      expect(world.notices, [Errors.voiceRoomMicrophoneSwitchFailed]);
    });

    testWidgets('unplugged while in use, the default takes over and stays', (
      tester,
    ) async {
      final world = await choosing(tester, chosen: 'cam');
      await plug(tester, world, ['usb', 'builtin']);
      expect(world.controller.microphoneId, isNull);
      expect(world.media.single.microphone, isNull);
      expect(world.controller.isMuted, isFalse);
      expect(world.notices, [Errors.voiceRoomMicrophoneGone]);

      await plug(tester, world, ['usb', 'cam']);
      expect(world.controller.microphoneId, isNull);
      expect(world.notices, hasLength(1));

      // It is still this device's choice for the next room.
      await world.controller.leave();
      await world.controller.join(_channel(_kitchen), title: '');
      expect(world.controller.microphoneId, 'cam');
    });

    testWidgets('unplugged while reconnecting, the default takes over', (
      tester,
    ) async {
      final world = await choosing(tester, chosen: 'cam');
      _FakeMedia.plugged = ['usb', 'builtin'];
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.controller.microphoneId, isNull);
      expect(world.media.last.microphoneOn, isTrue);
      expect(world.notices, [Errors.voiceRoomMicrophoneGone]);
    });

    testWidgets('survives a reconnect', (tester) async {
      final world = await choosing(tester, chosen: 'cam');
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      expect(world.media.last.microphone, 'cam');
      expect(world.media, hasLength(2));
    });

    testWidgets('one that won\'t open leaves the one before', (tester) async {
      final world = await choosing(tester, chosen: 'usb');
      _FakeMedia.broken.add('cam');
      await world.controller.chooseMicrophone('cam');
      await tester.pump();
      expect(world.controller.microphoneId, 'usb');
      expect(world.media.single.microphone, 'usb');
      expect(world.controller.isMuted, isFalse);
      expect(world.notices, [Errors.voiceRoomMicrophoneSwitchFailed]);

      await world.controller.leave();
      await world.controller.join(_channel(_kitchen), title: '');
      expect(world.controller.microphoneId, 'usb');
    });

    testWidgets('with no microphone left, you are muted and told', (
      tester,
    ) async {
      final world = await choosing(tester, chosen: 'cam');
      _FakeMedia.broken.add(null);
      await plug(tester, world, []);
      expect(world.controller.isMuted, isTrue);
      expect(world.media.single.microphoneOpen, isFalse);
      expect(world.notices, [Errors.voiceRoomMicrophoneFailed]);

      _FakeMedia.broken.clear();
      await world.controller.setMuted(false);
      expect(world.controller.isMuted, isFalse);
      expect(world.media.single.microphoneOn, isTrue);
    });

    testWidgets(
      'refreshMicrophones updates the list when the OS emits no hot-plug event (#6038)',
      (tester) async {
        final world = await choosing(tester, chosen: 'cam');
        // Plug in a third microphone without emitting ChatRoomMicrophonesChanged.
        _FakeMedia.plugged = ['usb', 'cam', 'headset'];
        expect(listed(world), ['usb', 'cam']);

        await world.controller.refreshMicrophones();
        expect(listed(world), ['usb', 'cam', 'headset']);

        // Unplug the chosen microphone silently; refreshing moves to default.
        _FakeMedia.plugged = ['usb', 'headset'];
        await world.controller.refreshMicrophones();
        await tester.pump();
        expect(listed(world), ['usb', 'headset']);
        expect(world.controller.microphoneId, isNull);
        expect(world.notices, [Errors.voiceRoomMicrophoneGone]);
      },
    );

    testWidgets(
      'a Bluetooth headset moves the microphone and the sound output together (#5988)',
      (tester) async {
        const headset = ChatRoomDeviceOutputs(
          hasHeadset: true,
          hasEarpiece: true,
        );
        const bare = ChatRoomDeviceOutputs(
          hasHeadset: false,
          hasEarpiece: true,
        );
        _FakeMedia.plugged = ['phone', 'bluetooth'];
        _FakeMedia.bluetooth.add('bluetooth');

        final world = await start(tester);
        await world.controller.join(_channel(_kitchen), title: 'Kitchen');
        world.device.emit(headset);
        await tester.pump();
        expect(world.controller.output, ChatRoomOutput.headset);
        expect(world.controller.microphoneId, isNull);

        // Picking the phone's microphone moves sound off the Bluetooth headset.
        await world.controller.chooseMicrophone('phone');
        await tester.pump();
        expect(world.controller.microphoneId, 'phone');
        expect(world.media.single.microphone, 'phone');
        expect(world.controller.output, ChatRoomOutput.speaker);
        expect(world.device.status?.output, ChatRoomOutput.speaker);

        // Picking the Bluetooth headset in the room bar does not leave the
        // microphone behind on the phone.
        world.controller.setOutput(ChatRoomOutput.headset);
        await tester.pump();
        expect(world.controller.output, ChatRoomOutput.headset);
        expect(world.controller.microphoneId, isNull);
        expect(world.media.single.microphone, isNull);

        // Moving to speaker and then picking the Bluetooth microphone moves
        // sound back to the headset too.
        world.controller.setOutput(ChatRoomOutput.speaker);
        await tester.pump();
        expect(world.controller.output, ChatRoomOutput.speaker);

        // A failed switch to the Bluetooth microphone leaves output on speaker.
        _FakeMedia.broken.add('bluetooth');
        await world.controller.chooseMicrophone('bluetooth');
        await tester.pump();
        expect(world.controller.output, ChatRoomOutput.speaker);
        expect(world.controller.microphoneId, isNull);
        expect(world.notices, [Errors.voiceRoomMicrophoneSwitchFailed]);

        _FakeMedia.broken.clear();
        await world.controller.chooseMicrophone('bluetooth');
        await tester.pump();
        expect(world.controller.microphoneId, 'bluetooth');
        expect(world.media.single.microphone, 'bluetooth');
        expect(world.controller.output, ChatRoomOutput.headset);
        expect(world.device.status?.output, ChatRoomOutput.headset);

        // Moving sound to the speaker in the room bar does not leave the
        // microphone behind on the Bluetooth headset.
        world.controller.setOutput(ChatRoomOutput.speaker);
        await tester.pump();
        expect(world.controller.output, ChatRoomOutput.speaker);
        expect(world.controller.microphoneId, isNull);
        expect(world.media.single.microphone, isNull);

        // Disconnecting on a phone that reports only ChatRoomDeviceOutputs
        // updates the list and falls back to the system default.
        await world.controller.chooseMicrophone('bluetooth');
        await tester.pump();
        _FakeMedia.plugged = ['phone'];
        world.device.emit(bare);
        await tester.pump();
        expect(world.controller.microphones, isEmpty);
        expect(world.controller.microphoneId, isNull);
        expect(world.controller.output, ChatRoomOutput.speaker);
        expect(world.notices.last, Errors.voiceRoomMicrophoneGone);
      },
    );

    testWidgets(
      'a remembered phone microphone agrees with output when Bluetooth is connected (#5988)',
      (tester) async {
        const headset = ChatRoomDeviceOutputs(
          hasHeadset: true,
          hasEarpiece: true,
        );
        SharedPreferences.setMockInitialValues({
          'chat_room_microphone': 'phone',
        });
        _FakeMedia.plugged = ['phone', 'bluetooth'];
        _FakeMedia.bluetooth.add('bluetooth');

        final world = await start(tester);
        final joining = world.controller.join(_channel(_kitchen), title: '');
        await tester.pump();
        world.device.emit(headset);
        await joining;
        await tester.pump();
        expect(world.controller.microphoneId, 'phone');
        expect(world.controller.output, ChatRoomOutput.speaker);
      },
    );

    testWidgets(
      'a wired headset lets the phone microphone and headphones output differ (#5988)',
      (tester) async {
        const headset = ChatRoomDeviceOutputs(
          hasHeadset: true,
          hasEarpiece: true,
        );
        _FakeMedia.plugged = ['phone', 'wired'];

        final world = await start(tester);
        await world.controller.join(_channel(_kitchen), title: 'Kitchen');
        world.device.emit(headset);
        await tester.pump();
        expect(world.controller.output, ChatRoomOutput.headset);

        await world.controller.chooseMicrophone('phone');
        await tester.pump();
        expect(world.controller.microphoneId, 'phone');
        expect(world.controller.output, ChatRoomOutput.headset);
      },
    );
  });

  group('the camera (#5845)', () {
    const usb = ChatRoomCamera(id: 'usb', name: 'USB camera');
    const desk = ChatRoomCamera(id: 'desk', name: 'Desk camera');

    /// In the room with the camera on.
    Future<_World> filming(WidgetTester tester) async {
      final world = await inside(tester);
      await world.controller.setCameraOn(true);
      await tester.pump();
      expect(world.media.last.cameraOn, isTrue);
      return world;
    }

    /// Says whose cameras are on and showing, by account.
    void see(_World world, Set<int> on, {Set<int>? showing}) {
      Set<String> named(Set<int> ids) => {
        for (final m in world.rooms[_kitchen]!)
          if (ids.contains(m.userId)) m.identity,
      };
      world.media.last.emit(
        ChatRoomMediaSeen(on: named(on), showing: named(showing ?? on)),
      );
    }

    /// Has [people] arrive in the kitchen.
    Future<void> arrive(
      WidgetTester tester,
      _World world,
      List<int> people,
    ) async {
      people.forEach(world.arrive);
      world.announce(_kitchen);
      await tester.pump();
      await tester.pump();
    }

    void talk(_World world, Set<int> people) => world.media.last.emit(
      ChatRoomMediaHeard(
        talking: {
          for (final m in world.rooms[_kitchen]!)
            if (people.contains(m.userId)) m.identity,
        },
        unreadable: const {},
      ),
    );

    testWidgets('is off at every join, and goes on and off', (tester) async {
      final world = await filming(tester);
      final controller = world.controller;
      expect(controller.isCameraOn, isTrue);
      await controller.setCameraOn(false);
      expect(controller.isCameraOn, isFalse);
      expect(world.media.single.cameraOn, isFalse);
      expect(controller.isMuted, isFalse);

      await controller.setCameraOn(true);
      await controller.join(_channel(_garage), title: 'Garage');
      await tester.pump();
      expect(controller.isCameraOn, isFalse);
      expect(world.media.last.filmed, isEmpty);
    });

    testWidgets('is only for someone who may talk, on a Quark that has it', (
      tester,
    ) async {
      final listener = await inside(tester, canTalk: false);
      expect(listener.controller.offersCamera, isFalse);
      await listener.controller.setCameraOn(true);
      expect(listener.media.single.filmed, isEmpty);

      final talker = await inside(tester);
      expect(talker.controller.offersCamera, isTrue);
      _FakeMedia.carriesCameras = false;
      expect(talker.controller.offersCamera, isFalse);
    });

    testWidgets('goes off with the right to talk, and stays off', (
      tester,
    ) async {
      final world = await filming(tester);
      final media = world.media.single;
      media.emit(const ChatRoomMediaTalkingAllowed(allowed: false));
      await tester.pump();
      expect(media.cameraOn, isFalse);
      media.emit(const ChatRoomMediaTalkingAllowed(allowed: true));
      await tester.pump();
      expect(world.controller.isCameraOn, isFalse);
      expect(media.cameraOn, isFalse);
    });

    testWidgets('comes back after a drop as it was', (tester) async {
      final world = await filming(tester);
      world.media.single.emit(const ChatRoomMediaDropped());
      await tester.pump();
      expect(world.controller.isCameraOn, isTrue);
      await waitForRejoin(tester);
      expect(world.media, hasLength(2));
      expect(world.media.last.cameraOn, isTrue);

      await world.controller.setCameraOn(false);
      world.media.last.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      expect(world.media, hasLength(3));
      expect(world.media.last.filmed, isEmpty);
    });

    for (final problem in ChatRoomCameraProblem.values) {
      testWidgets('${problem.name} says so and leaves you talking', (
        tester,
      ) async {
        final world = await inside(tester);
        _FakeMedia.cameraFails[null] = ChatRoomCameraFailed(problem);
        await world.controller.setCameraOn(true);
        await tester.pump();
        expect(world.controller.isCameraOn, isFalse);
        expect(world.controller.phase, ChatRoomPhase.inside);
        expect(world.media.single.microphoneOn, isTrue);
        expect(world.notices, [
          Errors.voiceRoomCamera(ChatRoomCameraFailed(problem), web: false),
        ]);

        // The next try is a new one.
        _FakeMedia.cameraFails.clear();
        await world.controller.setCameraOn(true);
        expect(world.media.single.cameraOn, isTrue);
      });
    }

    test('each problem has words of its own', () {
      expect({
        for (final problem in ChatRoomCameraProblem.values)
          for (final web in [true, false])
            Errors.voiceRoomCamera(ChatRoomCameraFailed(problem), web: web),
      }, hasLength(4));
    });

    testWidgets('turned off while it opens, it ends off', (tester) async {
      final world = await inside(tester);
      final opening = _FakeMedia.cameraOpening = Completer();
      unawaited(world.controller.setCameraOn(true));
      await tester.pump();
      unawaited(world.controller.setCameraOn(false));
      opening.complete();
      await tester.pump();
      expect(world.media.single.cameraOn, isFalse);
      expect(world.controller.isCameraOn, isFalse);
      expect(world.notices, isEmpty);
    });

    testWidgets('unplugged, it is off and says so', (tester) async {
      final world = await filming(tester);
      world.media.single
        ..cameraOn = false
        ..emit(const ChatRoomCameraStopped());
      await tester.pump();
      expect(world.controller.isCameraOn, isFalse);
      expect(world.notices, [Errors.voiceRoomCameraStopped]);
    });

    testWidgets('a computer chooses one, and remembers it', (tester) async {
      _FakeMedia.cameraList = [usb, desk];
      final world = await filming(tester);
      final controller = world.controller;
      expect(controller.cameras, [usb, desk]);
      expect(controller.cameraId, 'usb');
      expect(controller.canFlipCamera, isFalse);

      _FakeMedia.cameraFails['desk'] = StateError('in use');
      await controller.chooseCamera('desk');
      await tester.pump();
      expect(controller.cameraId, 'usb');
      expect(world.notices, [Errors.voiceRoomCameraSwitchFailed]);

      _FakeMedia.cameraFails.clear();
      await controller.chooseCamera('desk');
      expect(controller.cameraId, 'desk');
      await controller.join(_channel(_garage), title: 'Garage');
      await controller.setCameraOn(true);
      expect(world.media.last.filmed, ['desk']);

      // Gone the next time, the system's default takes over.
      _FakeMedia.cameraFails['desk'] = const ChatRoomCameraFailed(
        ChatRoomCameraProblem.missing,
      );
      await controller.join(_channel(_kitchen), title: 'Kitchen');
      await controller.setCameraOn(true);
      expect(world.media.last.filmed, ['desk', null]);
      expect(controller.isCameraOn, isTrue);
    });

    testWidgets('a phone goes from front to back and starts with the front', (
      tester,
    ) async {
      _FakeMedia.cameraList = [ChatRoomCamera.front, ChatRoomCamera.back];
      final world = await filming(tester);
      final controller = world.controller;
      expect(controller.canFlipCamera, isTrue);
      await controller.flipCamera();
      expect(controller.cameraId, ChatRoomCamera.back.id);
      await controller.flipCamera();
      expect(controller.cameraId, ChatRoomCamera.front.id);
      await controller.flipCamera();

      await controller.join(_channel(_garage), title: 'Garage');
      await controller.setCameraOn(true);
      expect(world.media.last.filmed, [null]);
    });

    testWidgets(
      'stops while a phone shows something else, and returns',
      (tester) async {
        final world = await filming(tester);
        final media = world.media.single;
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump();
        expect(media.cameraOn, isFalse);
        expect(media.microphoneOn, isTrue);
        expect(world.controller.isCameraOn, isTrue);
        for (final state in [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump();
        expect(media.cameraOn, isTrue);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    testWidgets('shows everyone whose camera is on, and who can be seen', (
      tester,
    ) async {
      final world = await inside(tester);
      await arrive(tester, world, [_ada, _bob]);
      see(world, {_me, _ada}, showing: {_me});
      final controller = world.controller;
      expect(
        [
          for (final p in controller.pictures)
            (p.person.id, p.isShowing, p.isOwn),
        ],
        [('$_me', true, true), ('$_ada', false, false)],
      );
      expect(controller.pictures.last.person.name, 'Ada L.');
      expect(controller.pictureOf(_ada), isNotNull);
      expect(controller.pictureOf(99), isNull);

      world.media.single.emit(const ChatRoomMediaDropped());
      expect(controller.pictures, isEmpty);
      await waitForRejoin(tester);
    });

    testWidgets('the window follows who talks, and keeps the last', (
      tester,
    ) async {
      final world = await inside(tester);
      await arrive(tester, world, [_ada, _bob]);
      final controller = world.controller;
      int? shown() => switch (controller.windowPicture?.person.id) {
        null => null,
        final id => int.parse(id),
      };
      expect(shown(), isNull);
      see(world, {_me});
      expect(shown(), _me);
      see(world, {_me, _ada, _bob});
      expect(shown(), _ada);
      talk(world, {_bob});
      expect(shown(), _bob);
      talk(world, {});
      expect(shown(), _bob);
      talk(world, {_me});
      expect(shown(), _bob);
      // Both talk: no jumping between them.
      talk(world, {_ada, _bob});
      expect(shown(), _bob);
      talk(world, {_ada});
      expect(shown(), _ada);
      // The one talking has no camera on.
      see(world, {_me, _bob});
      expect(shown(), _bob);
    });

    testWidgets('the window stays away from the channel, and once closed', (
      tester,
    ) async {
      final world = await inside(tester);
      final controller = world.controller;
      const channelView = 'channel';
      see(world, {_me});
      expect(controller.windowPicture, isNotNull);
      controller.setShownInChannel(channelView, isShown: true);
      expect(controller.windowPicture, isNull);
      controller.setShownInChannel(channelView, isShown: false);
      expect(controller.windowPicture, isNotNull);

      controller.closeWindow();
      expect(controller.windowPicture, isNull);
      see(world, {});
      see(world, {_me});
      expect(controller.windowPicture, isNull);
      // Seeing the channel again brings it back.
      controller
        ..setShownInChannel(channelView, isShown: true)
        ..setShownInChannel(channelView, isShown: false);
      expect(controller.windowPicture, isNotNull);
    });
  });

  group('who is heard', () {
    testWidgets('someone whose announcement opens, under their own key', (
      tester,
    ) async {
      final world = await start(tester);
      final ada = world.arrive(_ada);
      await world.controller.join(_channel(_kitchen), title: '');
      expect(world.media.single.playing, {
        ada.identity: {1: world.frameKey(ada, 1)},
      });
      expect(world.unheard, isEmpty);

      final bob = world.arrive(_bob);
      world.announce(_kitchen);
      await tester.pump();
      expect(world.media.single.playing.keys, [ada.identity, bob.identity]);
      expect(world.controller.people, hasLength(3));

      world.rooms[_kitchen]!.removeWhere((m) => m.userId == _ada);
      world.announce(_kitchen);
      await tester.pump();
      expect(world.media.single.playing.keys, [bob.identity]);
    });

    testWidgets('not someone whose announcement another key signed, sits '
        'under another joinId, or is old', (tester) async {
      final world = await start(tester);
      world.arrive(_ada, signer: _bob);
      final bob = world.arrive(_bob);
      world.put(
        _kitchen,
        ChatRoomMember(
          userId: _bob,
          joinId: crypto.newJoinId(),
          announcement: bob.announcement,
        ),
      );
      await world.controller.join(_channel(_kitchen), title: '');
      expect(world.media.single.playing, isEmpty);
      expect(world.unheard, [_ada, _bob]);

      world.rooms[_kitchen]!.clear();
      world.arrive(
        _ada,
        joinedAt: DateTime.now().subtract(const Duration(days: 2)),
      );
      world.announce(_kitchen);
      await tester.pump();
      expect(world.media.single.playing, isEmpty);
      expect(world.unheard, [_ada]);
    });

    testWidgets('not someone whose key isn\'t the pinned one, until it is '
        'verified', (tester) async {
      final world = await start(tester);
      final real = world.identities[_ada]!.sign.publicKey;
      await world.trust.observeSignKey(
        _ada,
        world.identities[_bob]!.sign.publicKey,
      );
      final ada = world.arrive(_ada);
      await world.controller.join(_channel(_kitchen), title: '');
      expect(world.media.single.playing, isEmpty);
      expect(world.unheard, [_ada]);

      await world.trust.markVerified(
        _ada,
        ChatPublicKeys(boxPublicKey: Uint8List(32), signPublicKey: real),
      );
      await tester.pump();
      expect(world.media.single.playing.keys, [ada.identity]);
      expect(world.unheard, isEmpty);
    });

    testWidgets('talking and unreadable come from the sound itself', (
      tester,
    ) async {
      final world = await start(tester);
      final ada = world.arrive(_ada);
      final bob = world.arrive(_bob);
      await world.controller.join(_channel(_kitchen), title: '');

      world.media.single.emit(
        ChatRoomMediaHeard(
          talking: {ada.identity, world.media.single.identity!},
          unreadable: {bob.identity},
        ),
      );
      expect(
        world.controller.people.where((p) => p.isTalking).map((p) => p.userId),
        [_ada, _me],
      );
      expect(world.unheard, [_bob]);
    });
  });

  group('names', () {
    testWidgets('of people in a room come from its members, once', (
      tester,
    ) async {
      final world = await start(tester);
      expect(world.controller.nameOf(_ada), 'Someone');
      expect(world.memberReads, 0);

      world
        ..arrive(_ada)
        ..announce(_kitchen)
        ..arrive(_bob)
        ..announce(_kitchen);
      await tester.pump();
      expect(world.memberReads, 1);
      expect(
        world.controller.personItems(_kitchen).map((p) => (p.id, p.name)),
        [('$_ada', 'Ada L.'), ('$_bob', 'bob')],
      );
      expect(world.controller.avatarVersionOf(_ada), 5);
      expect(world.controller.personItems(_garage), isEmpty);

      world.announce(_kitchen);
      await tester.pump();
      expect(world.memberReads, 1);
    });
  });

  group('a new channel key', () {
    testWidgets('moves what you send and your announcement to it', (
      tester,
    ) async {
      final world = await start(tester);
      final ada = world.arrive(_ada);
      await world.controller.join(_channel(_kitchen), title: '');
      final media = world.media.single;

      world.channelKeys.grant(_kitchen, 2, world.key(_kitchen, 2));
      await tester.pump();

      expect(world.media, hasLength(1), reason: 'the same connection');
      expect(media.keyIndex, 2);
      expect(media.sending[2], isNot(media.sending[1]));
      expect(media.playing[ada.identity], {
        1: world.frameKey(ada, 1),
        2: world.frameKey(ada, 2),
      });
      expect(world.joins, hasLength(2));
      expect(world.joins.last.joinId, world.joins.first.joinId);
      final key = world.key(_kitchen, 2);
      expect(
        crypto.openRoomJoin(
          world.joins.last.sealed,
          key,
          channelId: _kitchen,
          keyVersion: 2,
          userId: _me,
          signPublicKey: world.identities[_me]!.sign.publicKey,
          pinnedSignPublicKey: world.identities[_me]!.sign.publicKey,
        ),
        world.joins.first.joinId,
      );
      key.dispose();
    });

    testWidgets('of another channel changes nothing', (tester) async {
      final world = await inside(tester);
      world.channelKeys.grant(_garage, 2, world.key(_garage, 2));
      await tester.pump();
      expect(world.joins, hasLength(1));
      expect(world.media.single.keyIndex, 1);
    });

    testWidgets('wraps its index at 16 and keeps the newest 16', (
      tester,
    ) async {
      final world = await start(tester);
      for (var v = 2; v <= 18; v++) {
        world.channelKeys.grant(_kitchen, v, world.key(_kitchen, v));
      }
      await world.controller.join(_channel(_kitchen), title: '');
      final media = world.media.single;
      final me = world.rooms[_kitchen]!.single;
      expect(media.keyIndex, 2);
      expect(media.sending, hasLength(16));
      expect(media.sending[2], world.frameKey(me, 18));
      expect(media.sending[3], world.frameKey(me, 3));
    });
  });

  group('away from home', () {
    testWidgets('sound goes through the tunnel from joining to leaving', (
      tester,
    ) async {
      final world = await start(tester);
      world.usesTunnel = true;
      await world.controller.join(_channel(_kitchen), title: 'Kitchen');
      expect(world.tunnel, ['open', 'connected']);
      await world.controller.leave();
      expect(world.tunnel, ['open', 'connected', 'close']);
    });

    testWidgets('at home the tunnel is left alone', (tester) async {
      final world = await inside(tester);
      await world.controller.leave();
      expect(world.tunnel, isEmpty);
    });

    testWidgets('a port another app holds fails the join and says so', (
      tester,
    ) async {
      final world = await start(tester);
      world
        ..usesTunnel = true
        ..tunnelFails = const TunnelException(
          TunnelErrorCode.voicePortTaken,
          'in use',
        );
      await world.controller.join(_channel(_kitchen), title: 'Kitchen');
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.media, isEmpty);
      expect(world.leaves, hasLength(1), reason: 'the place is given back');
      expect(world.notices.single, contains('Another app on'));
    });

    testWidgets('leaving for the next room closes the port before it opens '
        'again', (tester) async {
      final world = await start(tester);
      world.usesTunnel = true;
      await world.controller.join(_channel(_kitchen), title: 'Kitchen');
      await world.controller.join(_channel(_garage), title: 'Garage');
      expect(world.tunnel, ['open', 'connected', 'close', 'open', 'connected']);
    });

    testWidgets('rejoins the right way when the phone leaves home and comes '
        'back', (tester) async {
      final world = await inside(tester);
      world.moveTo(tunnel: null);
      await waitForRejoin(tester);
      expect(world.joins, hasLength(1), reason: 'there is no way to go yet');

      world.moveTo(tunnel: true);
      expect(world.controller.phase, ChatRoomPhase.reconnecting);
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.joins, hasLength(2));
      expect(world.tunnel, ['open', 'connected']);

      // The tunnel still works at home, so only this ends its use.
      world.moveTo(tunnel: false);
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.joins, hasLength(3));
      expect(world.tunnel, ['open', 'connected', 'close']);

      world.moveTo(tunnel: false);
      await waitForRejoin(tester);
      expect(world.joins, hasLength(3), reason: 'nothing changed');
    });

    testWidgets('a way that changes while joining is followed once inside', (
      tester,
    ) async {
      final world = await start(tester);
      world.usesTunnel = true;
      _FakeMedia.onConnect = () => world.moveTo(tunnel: false);
      await world.controller.join(_channel(_garage), title: 'Garage');
      expect(world.controller.phase, ChatRoomPhase.reconnecting);
      _FakeMedia.onConnect = null;
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.tunnel, ['open', 'connected', 'close']);
    });
  });

  group('rejoining', () {
    testWidgets('gets back in after a drop, under a new joinId', (
      tester,
    ) async {
      final world = await inside(tester);
      world.media.single.emit(const ChatRoomMediaDropped());
      expect(world.controller.phase, ChatRoomPhase.reconnecting);
      expect(world.controller.isMuted, isFalse, reason: 'as it will be');
      expect(world.media.single.closed, isTrue);
      await tester.pump(
        VoiceRoomConfig.minRejoinWait - const Duration(milliseconds: 1),
      );
      expect(world.joins, hasLength(1), reason: 'it waits first');

      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.joins, hasLength(2));
      expect(world.joins.last.rejoin, isTrue);
      expect(world.joins.last.joinId, isNot(world.joins.first.joinId));
      expect(world.media.last.microphoneOn, isTrue);
    });

    testWidgets('keeps trying while the Quark restarts, then gives up after '
        'two minutes', (tester) async {
      final world = await inside(tester);
      world.joinFails = http.ClientException('no route');
      world.media.single.emit(const ChatRoomMediaDropped());

      await tester.pump(VoiceRoomConfig.rejoinFor ~/ 2);
      for (var i = 0; i < 10; i++) {
        await waitForRejoin(tester);
      }
      expect(world.joins.length, greaterThan(5));
      expect(world.controller.phase, ChatRoomPhase.reconnecting);

      await tester.pump(VoiceRoomConfig.rejoinFor);
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.notices, hasLength(1));
      final tries = world.joins.length;
      await waitForRejoin(tester);
      expect(world.joins, hasLength(tries));
    });

    // #5970: the old instance still holds the voice port, then stops.
    testWidgets('keeps trying while an update refuses voice, and gets back '
        'in', (tester) async {
      final world = await inside(tester);
      world.joinFails = const MessageException('voice is unavailable');
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      expect(world.joins, hasLength(greaterThan(1)));
      expect(world.controller.phase, ChatRoomPhase.reconnecting);

      world.joinFails = null;
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.notices, isEmpty);
    });

    testWidgets('does not push out a join from another device', (tester) async {
      final world = await inside(tester);
      world.arrive(_me);
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      expect(world.joins, hasLength(1));
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.notices, [Errors.voiceRoomJoinedElsewhere]);
    });

    testWidgets('stops when the channel is gone', (tester) async {
      final world = await inside(tester);
      world.joinFails = const ApiException(404, 'join');
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.notices, [Errors.voiceRoomRemoved]);
    });

    testWidgets('stays muted when it was', (tester) async {
      final world = await inside(tester);
      await world.controller.setMuted(true);
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.controller.isMuted, isTrue);
    });

    testWidgets('a second drop right away starts one run, not two', (
      tester,
    ) async {
      final world = await inside(tester);
      world.media.last.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      world.media.last.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      await waitForRejoin(tester);
      expect(world.joins, hasLength(3));
      expect(world.controller.phase, ChatRoomPhase.inside);
    });

    testWidgets('a new joinId is announced after 12 hours', (tester) async {
      final world = await inside(tester);
      await tester.pump(const Duration(hours: 11, minutes: 59));
      expect(world.joins, hasLength(1));
      await tester.pump(const Duration(minutes: 2));
      await waitForRejoin(tester);
      expect(world.joins, hasLength(2));
      expect(world.joins.last.joinId, isNot(world.joins.first.joinId));
      expect(world.controller.phase, ChatRoomPhase.inside);
    });
  });

  group('leaving', () {
    // #6011: someone takes you out, or you may no longer read the channel.
    for (final (what, fails, notice) in [
      ('taken out', null, Errors.voiceRoomTakenOut),
      (
        'out of the channel',
        const ApiException(404, 'fetch voice room'),
        Errors.voiceRoomRemoved,
      ),
    ]) {
      testWidgets('$what, it ends without rejoining and says why', (
        tester,
      ) async {
        final world = await inside(tester);
        world.rooms.clear();
        world.membersFail = fails;
        world.media.single.emit(const ChatRoomMediaRemoved());
        await tester.pump();
        expect(world.controller.phase, ChatRoomPhase.out);
        expect(world.media.single.closed, isTrue);
        expect(world.notices, [notice]);
        await waitForRejoin(tester);
        expect(world.joins, hasLength(1));
      });
    }

    testWidgets('taken out while reconnecting, it stays out and says so', (
      tester,
    ) async {
      final world = await inside(tester);
      world.media.single.emit(const ChatRoomMediaDropped());
      world.rooms.clear();
      world.joinFails = const ChatRoomTakenOut();
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.notices, [Errors.voiceRoomTakenOut]);
      final tries = world.joins.length;
      await waitForRejoin(tester);
      expect(world.joins, hasLength(tries));

      // It is not a ban.
      world.joinFails = null;
      await world.controller.join(_channel(_kitchen), title: 'Kitchen');
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.joins.last.rejoin, isFalse);
      await world.controller.leave();
    });

    testWidgets('taking someone out names the stay they were in', (
      tester,
    ) async {
      final world = await start(tester);
      final ada = world.arrive(_ada);
      final stay = await world.controller.stayOf(_kitchen, _ada);
      world.arrive(_ada);
      await world.controller.remove(_kitchen, stay!);
      expect(world.removed, [(_kitchen, _ada, ada.joinId)]);
      expect(await world.controller.stayOf(_kitchen, _bob), isNull);
    });

    testWidgets('being removed by joining elsewhere says so', (tester) async {
      final world = await inside(tester);
      world.rooms.clear();
      world.arrive(_me, channelId: _garage);
      world.media.single.emit(const ChatRoomMediaRemoved());
      await tester.pump();
      expect(world.notices, [Errors.voiceRoomJoinedElsewhere]);
    });

    testWidgets('joining another room leaves the first', (tester) async {
      final world = await inside(tester);
      await world.controller.join(_channel(_garage), title: 'Garage');
      await tester.pump();
      expect(world.leaves.single.$1, _kitchen);
      expect(world.media.first.closed, isTrue);
      expect(world.controller.channelId, _garage);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.notices, isEmpty);
    });

    testWidgets('chat locking leaves, and signing out leaves without asking '
        'the next account\'s Quark', (tester) async {
      var world = await inside(tester);
      world.locked = true;
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      world.account.notifyListeners();
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.leaves, hasLength(1));

      world = await inside(tester);
      world.account.value = null;
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.controller.rooms, isEmpty);
      expect(world.leaves, isEmpty);
      expect(world.media.single.closed, isTrue);
    });
  });

  group('saying in a direct message that someone is in voice (#5944)', () {
    Future<_World> join(WidgetTester tester, {bool isDirect = true}) async {
      final world = await start(tester);
      world.asksForMessage = true;
      await world.controller.join(
        _channel(_kitchen, isDirect: isDirect),
        title: 'Ada',
      );
      await tester.pump();
      return world;
    }

    testWidgets('is posted once connected, and never by a rejoin', (
      tester,
    ) async {
      final world = await join(tester);
      expect(world.posted, [
        '{"v":1,"text":"me is in voice","attachments":[],"room":{}}',
      ]);

      world.media.last.emit(const ChatRoomMediaDropped());
      await tester.pump();
      await waitForRejoin(tester);
      expect(world.joins.last.rejoin, isTrue);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.posts, hasLength(1));
    });

    testWidgets('is not posted unless the Quark asks', (tester) async {
      final world = await start(tester);
      await world.controller.join(
        _channel(_kitchen, isDirect: true),
        title: 'Ada',
      );
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.posts, isEmpty);
    });

    testWidgets('is never posted to a channel', (tester) async {
      final world = await join(tester, isDirect: false);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.posts, isEmpty);
    });

    testWidgets('is not posted when the sound doesn\'t connect', (
      tester,
    ) async {
      _FakeMedia.connectFails = StateError('no route');
      final world = await join(tester);
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.posts, isEmpty);
    });

    testWidgets('failing leaves you in the room', (tester) async {
      final world = await start(tester);
      world
        ..asksForMessage = true
        ..postFails = StateError('offline');
      await world.controller.join(
        _channel(_kitchen, isDirect: true),
        title: 'Ada',
      );
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.notices, isEmpty);
    });
  });

  // #5943: what pauses other sound.
  testWidgets('isIn turns true once for each join, not for a reconnect', (
    tester,
  ) async {
    final world = await inside(tester);
    var starts = 0;
    yieldPlayback(
      world.controller,
      () => world.controller.isIn,
      () => starts++,
    );
    world.media.single.emit(const ChatRoomMediaDropped());
    expect(world.controller.isIn, isTrue);
    await waitForRejoin(tester);
    expect(world.controller.phase, ChatRoomPhase.inside);
    expect(starts, 0);

    await world.controller.join(_channel(_garage), title: 'Garage');
    await tester.pump();
    expect(starts, 1);
    await world.controller.leave();
    expect(world.controller.isIn, isFalse);
    expect(starts, 1);
  });

  group('the device', () {
    const interrupted = ChatRoomDeviceInterrupted(isInterrupted: true);
    const resumed = ChatRoomDeviceInterrupted(isInterrupted: false);
    const bare = ChatRoomDeviceOutputs(hasHeadset: false, hasEarpiece: true);
    const headset = ChatRoomDeviceOutputs(hasHeadset: true, hasEarpiece: true);

    testWidgets('holds the room from the join until it is left', (
      tester,
    ) async {
      final world = await start(tester);
      expect(world._device, isNull, reason: 'nothing runs out of a room');

      final joined = world.controller.join(_channel(_kitchen), title: '#k');
      await tester.pump();
      await joined;
      expect(world.device.told.first?.title, '#k');
      expect(world.device.told.first?.isInside, isFalse);
      expect(world.device.status?.isInside, isTrue);
      expect(world.device.status?.isMuted, isFalse);
      expect(world.device.status?.canTalk, isTrue);

      world.media.single.emit(
        ChatRoomMediaHeard(talking: const {}, unreadable: const {'x'}),
      );
      await tester.pump();
      final told = world.device.told.length;
      world.media.single.emit(
        ChatRoomMediaHeard(talking: const {}, unreadable: const {}),
      );
      await tester.pump();
      expect(world.device.told, hasLength(told), reason: 'nothing it shows');

      await world.controller.leave();
      await tester.pump();
      expect(world.device.status, isNull);
      expect(world.media.single.closed, isTrue);
    });

    testWidgets('is let go of when joining fails', (tester) async {
      final world = await start(tester);
      world.joinFails = const ApiException(409, 'join');
      await world.controller.join(_channel(_kitchen), title: '');
      await tester.pump();
      expect(world.device.told, hasLength(2));
      expect(world.device.status, isNull);
    });

    testWidgets('is kept while reconnecting and from one room to the next', (
      tester,
    ) async {
      final world = await inside(tester);
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      await world.controller.join(_channel(_garage), title: 'Garage');
      await tester.pump();
      expect(world.device.told, isNot(contains(null)));
      expect(world.device.status?.title, 'Garage');
    });

    testWidgets('mutes and leaves from its notification', (tester) async {
      final world = await inside(tester);
      world.device.emit(const ChatRoomDeviceMuted(isMuted: true));
      await tester.pump();
      expect(world.controller.isMuted, isTrue);
      expect(world.device.status?.isMuted, isTrue);

      world.device.emit(const ChatRoomDeviceLeft());
      await tester.pump();
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.leaves, hasLength(1));
      expect(world.device.status, isNull);
    });

    testWidgets('is not told the name while Hide names is on', (tester) async {
      final world = await inside(tester);
      expect(world.device.status?.title, 'Kitchen');
      world.hidesNames.value = true;
      await tester.pump();
      expect(world.device.status?.title, 'Voice room');
      expect(world.controller.title, 'Kitchen');
    });

    testWidgets('a phone call mutes you and pauses the sound until it ends', (
      tester,
    ) async {
      final world = await inside(tester);
      final media = world.media.single;
      world.device.emit(interrupted);
      await tester.pump();
      expect(media.paused, isTrue);
      expect(media.microphoneOn, isFalse);
      expect(world.controller.isMuted, isTrue);
      expect(world.controller.phase, ChatRoomPhase.inside);

      world.device.emit(resumed);
      await tester.pump();
      expect(media.paused, isFalse);
      expect(media.microphoneOn, isTrue);
      expect(world.controller.isMuted, isFalse);
    });

    testWidgets('after a phone call you are still muted if you were', (
      tester,
    ) async {
      final world = await inside(tester);
      await world.controller.setMuted(true);
      world.device.emit(interrupted);
      world.device.emit(resumed);
      await tester.pump();
      expect(world.media.single.paused, isFalse);
      expect(world.controller.isMuted, isTrue);
    });

    testWidgets('rejoining during a phone call stays paused', (tester) async {
      final world = await inside(tester);
      world.device.emit(interrupted);
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.media.last.paused, isTrue);
      expect(world.media.last.opened, 0);

      world.device.emit(resumed);
      await tester.pump();
      expect(world.media.last.paused, isFalse);
      expect(world.media.last.microphoneOn, isTrue);
    });

    testWidgets(
      'turning the microphone on takes the room back from a phone call that never '
      'said it ended',
      (tester) async {
        final world = await inside(tester);
        world.device.emit(interrupted);
        await tester.pump();
        await world.controller.setMuted(false);
        expect(world.media.single.paused, isFalse);
        expect(world.media.single.microphoneOn, isTrue);
      },
    );

    testWidgets('a phone call in one room does not pause the next', (
      tester,
    ) async {
      final world = await inside(tester);
      world.device.emit(interrupted);
      await world.controller.leave();
      await tester.pump();
      await world.controller.join(_channel(_garage), title: '');
      expect(world.media.last.paused, isFalse);
      expect(world.controller.isMuted, isFalse);
    });

    testWidgets('sound comes from the speaker unless you pick the earpiece', (
      tester,
    ) async {
      final world = await inside(tester);
      expect(world.controller.outputs, [ChatRoomOutput.speaker]);
      world.device.emit(bare);
      await tester.pump();
      expect(world.controller.outputs, [
        ChatRoomOutput.speaker,
        ChatRoomOutput.earpiece,
      ]);
      expect(world.device.status?.output, ChatRoomOutput.speaker);

      world.controller.setOutput(ChatRoomOutput.earpiece);
      await tester.pump();
      expect(world.controller.output, ChatRoomOutput.earpiece);
      expect(world.device.status?.output, ChatRoomOutput.earpiece);

      world.controller.setOutput(ChatRoomOutput.headset);
      expect(world.controller.output, ChatRoomOutput.earpiece);
    });

    testWidgets('connecting headphones moves the sound to them, and taking '
        'them away moves it back', (tester) async {
      final world = await inside(tester);
      world.device.emit(bare);
      world.controller.setOutput(ChatRoomOutput.earpiece);
      world.device.emit(headset);
      await tester.pump();
      expect(world.controller.outputs, [
        ChatRoomOutput.headset,
        ChatRoomOutput.speaker,
      ]);
      expect(world.device.status?.output, ChatRoomOutput.headset);
      expect(world.device.status?.hasHeadset, isTrue);

      world.controller.setOutput(ChatRoomOutput.speaker);
      world.device.emit(headset);
      await tester.pump();
      expect(
        world.device.status?.output,
        ChatRoomOutput.speaker,
        reason: 'the same headphones do not take it back',
      );

      world.device.emit(bare);
      world.device.emit(headset);
      world.device.emit(bare);
      await tester.pump();
      expect(world.device.status?.output, ChatRoomOutput.speaker);
    });

    testWidgets('the next room starts at the speaker again', (tester) async {
      final world = await inside(tester);
      world.device.emit(bare);
      world.controller.setOutput(ChatRoomOutput.earpiece);
      await world.controller.leave();
      await tester.pump();
      await world.controller.join(_channel(_kitchen), title: '');
      expect(world.controller.output, ChatRoomOutput.speaker);
    });
  });

  group('a computer that slept', () {
    Future<_World> asleep(WidgetTester tester, Duration slept) async {
      final world = await inside(tester);
      final woke = DateTime.now().add(slept);
      world.now = () => woke;
      world.media.single.emit(const ChatRoomMediaDropped());
      await waitForRejoin(tester);
      return world;
    }

    const computer = TargetPlatformVariant({TargetPlatform.linux});

    testWidgets('rejoins within two minutes', variant: computer, (
      tester,
    ) async {
      final world = await asleep(tester, const Duration(seconds: 90));
      expect(world.controller.phase, ChatRoomPhase.inside);
      expect(world.joins, hasLength(2));
    });

    testWidgets('leaves after longer', variant: computer, (tester) async {
      final world = await asleep(tester, const Duration(hours: 8));
      expect(world.controller.phase, ChatRoomPhase.out);
      expect(world.joins, hasLength(1));
      expect(world.leaves, hasLength(1));
      expect(world.notices, [Errors.voiceRoomLost(null)]);
    });

    testWidgets('leaves even if the connection lived', variant: computer, (
      tester,
    ) async {
      final world = await inside(tester);
      final woke = DateTime.now().add(const Duration(hours: 8));
      world.now = () => woke;
      await tester.pump(VoiceRoomConfig.wakeCheckEvery);
      expect(world.controller.phase, ChatRoomPhase.out);
    });

    testWidgets('is not a phone held up by a long call', (tester) async {
      final world = await asleep(tester, const Duration(hours: 1));
      expect(world.controller.phase, ChatRoomPhase.inside);
    });
  });

  test('the wire shapes', () {
    final joinId = base64Encode(List.generate(16, (i) => i));
    final entry = ChatRoomEntry.fromJson({
      'room': {
        'channelId': 7,
        'members': [
          {'userId': 2, 'joinId': joinId, 'announcement': 'AQI='},
        ],
      },
      'canTalk': true,
      'url': '/x/',
      'token': 't',
      'postMessage': true,
    });
    expect(entry.postMessage, isTrue);
    expect(entry.members.single.identity, '2:000102030405060708090a0b0c0d0e0f');
    expect(entry.members.single.announcement, [1, 2]);
  });
}
