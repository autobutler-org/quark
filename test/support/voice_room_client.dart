import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/chat_room_media_livekit.dart';

/// The Quark that `TestClients` in internal/voice runs (#5980). It serves the
/// web app's page too.
final Uri _quark = kIsWeb
    ? Uri.base.resolve('/')
    : Uri.parse('http://127.0.0.1:41985/');

const _keyIndex = 5;

Future<dynamic> _tell(String path, Map<String, String> body) async =>
    _read(path, await http.post(_quark.resolve(path), body: body));

dynamic _read(String path, http.Response response) {
  // Members are read in the background, also while a frame is drawn.
  expectSync(response.statusCode, 200, reason: '$path: ${response.body}');
  return jsonDecode(response.body);
}

/// Waits until [done], and fails saying [what] didn't happen.
Future<void> until(
  FutureOr<bool> Function() done, {
  required String Function() what,
  Duration within = const Duration(seconds: 20),
}) async {
  final limit = DateTime.now().add(within);
  while (!await done()) {
    if (DateTime.now().isAfter(limit)) fail('waited in vain for ${what()}');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// One real client of a voice room: the app's own [LiveKitRoomMedia] over a
/// real connection to a real Quark. In place of announcements, each identity's
/// key is worked out from the identity, which is new at every [join].
///
/// One to a process or page. The browser's encryption worker is shared by a
/// whole page and finds a stream by the id the server gave its sender's, so of
/// two clients on one page only the last would hear somebody both listen to.
class VoiceRoomClient {
  /// Is [name] to the others.
  VoiceRoomClient(this.name);

  /// The account.
  final String name;

  late final LiveKitRoomMedia media = LiveKitRoomMedia(_onEvent);
  late final String identity;
  late final String _joinId;
  late final Timer _follow;
  Map<String, String> _members = {};
  final Set<String> _known = {};
  bool _closed = false;

  /// Gets this process an account, and how long to leave the room alone.
  static Future<({String name, Duration idle})> enter() async {
    final setup = await _tell('enter', {
      'on': kIsWeb ? 'web' : defaultTargetPlatform.name,
    });
    return (
      name: setup['name'] as String,
      idle: Duration(seconds: setup['idleSeconds'] as int),
    );
  }

  /// Says how [name]'s test went.
  static Future<void> report(String name, {String problem = ''}) =>
      _tell('report', {'as': name, 'problem': problem});

  /// Waits until everyone has come to [step], and answers with their names.
  Future<List<String>> everyoneAt(String step) async {
    dynamic people;
    await until(
      () async =>
          (people = await _tell('step', {'as': name, 'step': step})) != null,
      within: const Duration(minutes: 1),
      what: () => 'everyone to come to "$step"',
    );
    return (people as List).cast<String>();
  }

  /// How often the connection dropped.
  int _drops = 0;
  bool _removed = false;
  Set<String> _talking = {};
  Set<String> _unreadable = {};

  Set<String> _on = {};
  Set<String> _showing = {};

  /// The names of everyone whose camera is on, and of those who can be seen.
  Set<String> get on => _named(_on);
  Set<String> get showing => _named(_showing);

  /// Waits until the cameras of [people] are known to be on.
  Future<void> isTold(Iterable<String> people) => until(
    () => on.containsAll(people),
    what: () => '$name to be told of the cameras of $people, only $on',
  );

  /// Puts the pictures of [people] on the screen, each [size]. Nobody else is.
  Future<void> show(
    WidgetTester tester,
    Iterable<String> people, {
    Size size = small,
  }) async {
    await isTold(people);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: [
            for (final person in people)
              OverflowBox(
                key: ValueKey(_members[person]),
                maxWidth: double.infinity,
                maxHeight: double.infinity,
                child: SizedBox.fromSize(
                  size: size,
                  child: media.pictureOf(_members[person]!),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static const small = Size(320, 180);
  static const large = Size(1280, 720);

  static const _pictureStats = [
    'frameHeight',
    'packetsReceived',
    'framesReceived',
    'framesDecoded',
    'keyFramesDecoded',
    'pliCount',
  ];

  /// Waits until [others] can all be seen, [height] pixels high.
  Future<void> sees(Iterable<String> others, {int height = 360}) =>
      Future.wait([
        for (final other in others)
          () async {
            Map<dynamic, dynamic>? got;
            await until(
              () async {
                got = (await media.streamStats('video'))[_members[other]];
                return num.tryParse('${got?['frameHeight']}') == height &&
                    showing.contains(other);
              },
              what: () =>
                  '$name to see $other $height high: on $on, '
                  'showing $showing, unreadable $unreadable, drops $_drops, '
                  '${{for (final key in _pictureStats) key: got?[key]}}',
            );
          }(),
      ]);

  /// Waits until the Quark sends no pictures of [others].
  Future<void> stopsSeeing(Iterable<String> others) => until(
    () => showing.intersection(others.toSet()).isEmpty,
    what: () => '$name to stop seeing $others: $showing',
  );

  /// How much of the sound of [other] had to be made up, in samples: what a
  /// break in it sounds like.
  Future<num> missedOf(String other) async {
    final stats = (await media.streamStats('audio'))[_members[other]];
    num read(String key) => num.tryParse('${stats?[key]}') ?? 0;
    return read('concealedSamples') - read('silentConcealedSamples');
  }

  /// The names of everyone shown as talking, and of those who can't be read.
  Set<String> get talking => _named(_talking);
  Set<String> get unreadable => _named(_unreadable);

  Set<String> _named(Set<String> identities) => {
    for (final MapEntry(:key, :value) in _members.entries)
      if (identities.contains(value)) key,
  };

  void _onEvent(ChatRoomMediaEvent event) {
    switch (event) {
      case ChatRoomMediaDropped():
        _drops++;
      case ChatRoomMediaRemoved():
        _drops++;
        _removed = true;
      case ChatRoomMediaHeard(:final talking, :final unreadable):
        _talking = talking;
        _unreadable = unreadable;
      case ChatRoomMediaSeen(:final on, :final showing):
        _on = on;
        _showing = showing;
      case ChatRoomCameraStopped():
        fail('the camera of $name stopped');
      case ChatRoomMediaTalkingAllowed() || ChatRoomMicrophonesChanged():
    }
  }

  void expectNoDrop() => expect(_drops, 0, reason: '$name was dropped');

  /// Has someone else take this client out, and waits until it is told so.
  Future<void> isTakenOut() async {
    await _tell('remove', {'as': name, 'joinId': _joinId});
    await until(() => _drops > 0, what: () => '$name to be taken out');
    expect(_removed, isTrue, reason: '$name took it for a lost connection');
  }

  static ChatRoomKeyRing _keysOf(String identity) => {
    _keyIndex: Uint8List.fromList(
      identity.split(':').last.padRight(32, '-').codeUnits.sublist(0, 32),
    ),
  };

  /// Joins the room, under a new identity.
  Future<void> join() async {
    final joined = await _tell('join', {'as': name});
    identity = joined['identity'] as String;
    _joinId = joined['joinId'] as String;
    await media.connect(
      url: Uri.parse(joined['url'] as String),
      token: joined['token'] as String,
      identity: identity,
      keys: _keysOf(identity),
      keyIndex: _keyIndex,
    );
    _follow = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _readMembers(),
    );
  }

  /// Follows who is in the room, as `ChatRoomController` does.
  Future<void> _readMembers() async {
    final members = Map<String, String>.from(
      _read('members', await http.get(_quark.resolve('members'))) as Map,
    );
    if (_closed) return;
    _members = members;
    for (final gone in _known.difference(members.values.toSet())) {
      _known.remove(gone);
      await media.removeKeys(gone);
    }
    for (final other in members.values) {
      if (other == identity || !_known.add(other)) continue;
      await media.setKeys(other, _keysOf(other));
    }
  }

  /// Opens the microphone and unmutes it.
  Future<void> talk() async {
    await media.openMicrophone();
    media.setMicrophoneOn(true);
  }

  /// What WebRTC counted on [other]'s sound: packets that arrived, samples
  /// that decrypted, and samples that reached what plays them.
  Future<({num packets, num played, num level})> soundOf(String other) async {
    final stats =
        (await media.streamStats('audio'))[_members[other]] ?? const {};
    num read(String key) => num.tryParse('${stats[key]}') ?? 0;
    return (
      packets: read('packetsReceived'),
      played: read('jitterBufferEmittedCount'),
      level: read('audioLevel'),
    );
  }

  /// Waits until [others] are all shown as talking and their sound decrypts
  /// and reaches what plays it.
  Future<void> hears(Iterable<String> others) =>
      Future.wait([for (final other in others) _hears(other)]);

  Future<void> _hears(String other) async {
    final before = await soundOf(other);
    var now = before;
    await until(
      () async {
        now = await soundOf(other);
        return now.played > before.played &&
            now.packets > before.packets &&
            talking.contains(other) &&
            !unreadable.contains(other);
      },
      what: () =>
          '$name to hear $other: $now, talking $talking, '
          'unreadable $unreadable, drops $_drops',
    );
  }

  /// Waits until [other] is not shown as talking for a while.
  Future<void> stopsHearing(String other) async {
    var quietSince = DateTime.now();
    await until(() {
      if (talking.contains(other)) quietSince = DateTime.now();
      return DateTime.now().difference(quietSince) > const Duration(seconds: 2);
    }, what: () => '$name to stop hearing $other');
  }

  /// Leaves for good. Without [tell], as an app whose connection dropped does.
  Future<void> leave({bool tell = true}) async {
    if (_closed) return;
    _closed = true;
    _follow.cancel();
    await media.close();
    if (tell) {
      await _tell('leave', {'as': name, 'joinId': _joinId});
    }
  }
}
