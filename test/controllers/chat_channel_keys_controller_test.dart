import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat_read_cache.dart';
import '../support/fake_search_index.dart' show FakeChatIdentity;

const _channel = 7;

/// One channel on a Quark that stores what clients send, the way the real
/// one does: the first grant per member and version wins, and it can't sign.
class _FakeQuark {
  _FakeQuark(this.crypto);

  final ChatCrypto crypto;

  /// The identity each client holds, by the id the channel knows it by.
  final Map<int, ChatIdentity> members = {};

  /// The public keys the Quark serves for each id: account keys, or in an
  /// anonymous channel (#2949) the keys a client published for it.
  final Map<int, ChatPublicKeys> published = {};

  /// Ids the channel list leaves out, as it does an admin not in the channel.
  final Set<int> unlisted = {};

  /// How many times each id published channel keys.
  final Map<int, int> puts = {};
  int current = 0;
  bool rotationNeeded = false;
  final Map<(int, int), ChatKeyGrant> grants = {};
  final List<ChatChannelEvent> events = [];

  /// Grants handed back, as (version, account).
  final List<(int, int)> rejected = [];

  /// How many more version creations answer 404 "no chat keys for that
  /// account", as a Quark that lacks the caller's X-Wing key does (#5244).
  int keysMissingFor = 0;

  /// Every version creation the clients asked for, answered or not.
  int creates = 0;

  /// How many times a client republished its account keys.
  int republishes = 0;

  /// Whether every request fails as one to a Quark out of reach does.
  bool offline = false;

  void _reach() {
    if (offline) throw http.ClientException('no route');
  }

  T _reached<T>(T value) {
    _reach();
    return value;
  }

  Uint8List signKeyOf(int user) => published[user]!.signPublicKey;

  /// A client for [me], the id the channel knows it by. In an anonymous
  /// channel (#2949) that is a pseudonym, and [account] is the account id
  /// behind it.
  ChatChannelKeysController client(
    int me, {
    int? account,
    ChatIdentityTrustStore? trustStore,
    ChatReadCacheController? readCache,
  }) {
    Future<ChatChannelEvent?> store(
      int channelId,
      int version,
      Uint8List sealedKey,
      Uint8List signature,
    ) async {
      if (version != current + 1) return null;
      current = version;
      rotationNeeded = false;
      grants[(version, me)] = ChatKeyGrant(
        version: version,
        userId: me,
        sealedKey: sealedKey,
        grantedBy: me,
        granterSignKey: signKeyOf(me),
        signature: signature,
      );
      final event = ChatChannelEvent(
        id: events.length + 1,
        channelId: channelId,
        kind: ChatChannelEvent.keyCreated,
        actorId: me,
        payload: '{"version":$version}',
        createdAt: DateTime.utc(2026),
      );
      events.add(event);
      return event;
    }

    return ChatChannelKeysController(
      identity: () => members[me],
      crypto: () => crypto,
      userId: () => account ?? me,
      readCache: readCache,
      trustStore:
          trustStore ??
          ChatIdentityTrustStore(
            persist: false,
            activeHost: () => 'fake.local',
            selfUserId: () => account ?? me,
          ),
      listChannels: () async => [
        if (offline) throw http.ClientException('no route'),
        if (!unlisted.contains(me))
          ChatChannel(
            id: _channel,
            name: 'c',
            anonymous: account != null,
            selfId: account == null ? null : me,
          ),
      ],
      putChannelKeys: (channelId, keys) async {
        _reach();
        if (account == null) return null;
        puts[me] = (puts[me] ?? 0) + 1;
        published[me] = keys;
        return me;
      },
      fetchKeys: (channelId) async => ChatChannelKeys(
        currentVersion: _reached(current),
        versions: [for (var v = 1; v <= current; v++) v],
        grants: [
          for (final g in grants.values)
            if (g.userId == me) g,
        ],
        rotationNeeded: rotationNeeded,
      ),
      republishKeys: () async => republishes++,
      createVersion: (channelId, version, sealedKey, signature) async {
        creates++;
        if (keysMissingFor > 0) {
          keysMissingFor--;
          throw ApiException(404, 'create key $version');
        }
        // The ordinary route refuses a version nobody's departure asked for.
        if (current > 0 && !rotationNeeded) return null;
        return store(channelId, version, sealedKey, signature);
      },
      regenerateVersion: store,
      fetchPending: (channelId) async => ChatPendingGrants(
        pending: [
          for (var v = 1; v <= current; v++)
            if (grants.containsKey((v, me)))
              for (final entry in published.entries)
                if (!grants.containsKey((v, entry.key)))
                  ChatPendingGrant(
                    version: v,
                    userId: entry.key,
                    kemPublicKey: entry.value.kemPublicKey!,
                  ),
        ],
        currentVersion: current,
        rotationNeeded: rotationNeeded,
      ),
      uploadGrants: (channelId, uploads) async {
        for (final g in uploads) {
          grants.putIfAbsent(
            (g.version, g.userId),
            () => ChatKeyGrant(
              version: g.version,
              userId: g.userId,
              sealedKey: g.sealedKey,
              grantedBy: me,
              granterSignKey: signKeyOf(me),
              signature: g.signature,
            ),
          );
        }
      },
      signEvent: (channelId, eventId, signature) async {
        final i = events.indexWhere((e) => e.id == eventId);
        final e = events[i];
        events[i] = ChatChannelEvent(
          id: e.id,
          channelId: e.channelId,
          kind: e.kind,
          actorId: e.actorId,
          payload: e.payload,
          createdAt: e.createdAt,
          signature: signature,
          signerSignKey: signKeyOf(me),
        );
      },
      rejectGrant: (channelId, version) async {
        // This fake holds one channel's grants; another channel has none.
        if (channelId != _channel) return;
        rejected.add((version, me));
        grants.remove((version, me));
      },
    );
  }
}

/// Real libsodium against a fake Quark (#2417). Accounts: 1 alice, 2 bob,
/// 3 carol.
void main() {
  late ChatCrypto crypto;
  late _FakeQuark quark;

  setUpAll(() async => crypto = await ChatCrypto.load());
  setUp(() => quark = _FakeQuark(crypto));

  /// Gives [user] an identity and publishes its account keys.
  void publish(int user) {
    final identity = crypto.generateIdentity();
    quark.members[user] = identity;
    quark.published[user] = identity.publicKeys;
  }

  /// Gives [user] an account identity the Quark serves nowhere: in an
  /// anonymous channel only the keys its client publishes count.
  void enroll(int user) => quark.members[user] = crypto.generateIdentity();

  /// Publishes [users] and creates an initialized client for the first user
  /// (usually Alice) after calling `ensureKeys(_channel)`.
  Future<ChatChannelKeysController> startChannel({
    List<int> users = const [1, 2],
    int owner = 1,
  }) async {
    for (final user in users) {
      publish(user);
    }
    final client = quark.client(owner);
    await client.ensureKeys(_channel);
    return client;
  }

  /// Builds an in-memory [ChatIdentityTrustStore] scoped to `fake.local` for
  /// [selfUserId].
  ChatIdentityTrustStore trustStoreFor(int selfUserId) =>
      ChatIdentityTrustStore(
        persist: false,
        activeHost: () => 'fake.local',
        selfUserId: () => selfUserId,
      );

  test('a version refused for missing keys republishes them and retries '
      'once', () async {
    publish(1);
    quark.keysMissingFor = 1;

    await quark.client(1).ensureKeys(_channel);

    expect(quark.republishes, 1);
    expect(quark.creates, 2);
    expect(quark.current, 1);
  });

  test('in an anonymous channel a refusal for missing keys re-puts the '
      'channel keys, not the account keys', () async {
    const pseudonym = -11;
    enroll(pseudonym);
    quark.keysMissingFor = 1;
    final here = crypto.channelIdentity(quark.members[pseudonym]!, _channel);
    addTearDown(here.dispose);

    await quark.client(pseudonym, account: 1).ensureKeys(_channel);

    expect(quark.republishes, 0);
    expect(quark.puts[pseudonym], 2, reason: 'once to join, once to retry');
    expect(quark.published[pseudonym]!.kemPublicKey, here.kem.publicKey);
    expect(quark.creates, 2);
    expect(quark.current, 1);
  });

  test('a second refusal for missing keys is not retried again', () async {
    publish(1);
    quark.keysMissingFor = 2;

    await expectLater(
      quark.client(1).ensureKeys(_channel),
      throwsA(isA<ApiException>()),
    );
    expect(quark.republishes, 1);
    expect(quark.creates, 2);
  });

  /// Whether [a] and [b] opened the same key for [version].
  void sameKey(
    ChatChannelKeysController a,
    ChatChannelKeysController b,
    int v,
  ) {
    final message = Uint8List.fromList(utf8.encode('hi'));
    final sealed = crypto.encrypt(message, a.keyFor(_channel, v)!);
    expect(crypto.decrypt(sealed, b.keyFor(_channel, v)!), message);
  }

  test('the first member to open a channel creates version 1', () async {
    publish(1);
    final alice = quark.client(1);

    expect(await alice.ensureKeys(_channel), isFalse);

    expect(quark.current, 1);
    expect(alice.currentVersion(_channel), 1);
    expect(alice.keyFor(_channel, 1), isNotNull);
    final event = quark.events.single;
    expect(alice.verifyEvent(event), isTrue);
  });

  test('a member waits until someone shares the key, then opens it', () async {
    publish(1);
    final alice = quark.client(1);
    await alice.ensureKeys(_channel);
    publish(2);
    final bob = quark.client(2);

    expect(await bob.ensureKeys(_channel), isTrue);
    expect(bob.isWaiting(_channel), isTrue);
    expect(bob.keyFor(_channel, 1), isNull);
    expect(quark.current, 1, reason: 'a waiting member must not rotate');

    await alice.ensureKeys(_channel);
    expect(await bob.ensureKeys(_channel), isFalse);
    expect(bob.isWaiting(_channel), isFalse);
    sameKey(alice, bob, 1);
  });

  test('a forged or misaddressed grant is rejected', () async {
    final alice = await startChannel();
    final real = quark.grants[(1, 2)]!;
    final mallory = crypto.generateIdentity();
    // The Quark swaps in a key of its own, signed by a key that isn't
    // alice's but claiming to be hers.
    final forgedKey = crypto.seal(
      crypto.newChannelKey().extractBytes(),
      quark.members[2]!.kem.publicKey,
    );
    quark.grants[(1, 2)] = ChatKeyGrant(
      version: 1,
      userId: 2,
      sealedKey: forgedKey,
      grantedBy: 1,
      granterSignKey: quark.signKeyOf(1),
      signature: crypto.sign(
        crypto.grantMessage(
          channelId: _channel,
          version: 1,
          userId: 2,
          sealedKey: forgedKey,
        ),
        mallory,
      ),
    );
    final bob = quark.client(2);

    expect(await bob.ensureKeys(_channel), isTrue);
    expect(bob.keyFor(_channel, 1), isNull);
    expect(quark.rejected, [(1, 2)], reason: 'bob hands the forgery back');
    expect(quark.grants[(1, 2)], isNull);

    // alice's real grant, replayed as if for another channel, fails too.
    final replayed = quark.client(2);
    quark.grants[(1, 2)] = real;
    expect(await replayed.ensureKeys(_channel + 1), isTrue);

    expect(await replayed.ensureKeys(_channel), isFalse);
    sameKey(alice, replayed, 1);
  });

  test('a signed grant that won\'t open is handed back and refilled', () async {
    final alice = await startChannel(users: const [1, 2, 3]);
    // carol, a member, squats bob's grant first: signed by her, but sealed
    // to nobody's key.
    final garbage = crypto.seal(
      crypto.newChannelKey().extractBytes(),
      crypto.generateIdentity().kem.publicKey,
    );
    quark.grants[(1, 2)] = ChatKeyGrant(
      version: 1,
      userId: 2,
      sealedKey: garbage,
      grantedBy: 3,
      granterSignKey: quark.signKeyOf(3),
      signature: crypto.sign(
        crypto.grantMessage(
          channelId: _channel,
          version: 1,
          userId: 2,
          sealedKey: garbage,
        ),
        quark.members[3]!,
      ),
    );
    final bob = quark.client(2);

    expect(await bob.ensureKeys(_channel), isTrue);
    expect(quark.rejected, [(1, 2)]);
    // Now pending again, so alice's next pass fills a grant that opens.
    await alice.ensureKeys(_channel);
    expect(await bob.ensureKeys(_channel), isFalse);
    sameKey(alice, bob, 1);
  });

  test('rotation creates the next version for the remaining members', () async {
    final alice = await startChannel();
    quark.rotationNeeded = true;

    expect(await alice.ensureKeys(_channel), isFalse);

    expect(quark.current, 2);
    expect(alice.currentVersion(_channel), 2);
    final bob = quark.client(2);
    expect(await bob.ensureKeys(_channel), isFalse);
    sameKey(alice, bob, 1);
    sameKey(alice, bob, 2);
  });

  test('chat_key_needed has a holder share the key unprompted', () async {
    final alice = await startChannel(users: const [1]);
    final events = StreamController<FileEvent>();
    addTearDown(events.close);
    alice.start(events: events.stream, lockSignal: ChangeNotifier());
    publish(3);

    events.add(
      const FileEvent(
        kind: 'chat_key_needed',
        path: '',
        data: {'channelId': _channel},
      ),
    );
    for (var i = 0; i < 100 && !quark.grants.containsKey((1, 3)); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    final carol = quark.client(3);
    expect(await carol.ensureKeys(_channel), isFalse);
    sameKey(alice, carol, 1);
  });

  /// The member_set or member_removed event alice's change of account
  /// [userId] came back with, unsigned.
  ChatChannelEvent memberEvent(
    int userId,
    Set<ChatPermission>? permissions, {
    int actor = 1,
  }) {
    final names = permissions?.map((p) => '"${p.id}"').join(',');
    final event = ChatChannelEvent(
      id: quark.events.length + 1,
      channelId: _channel,
      kind: permissions == null
          ? ChatChannelEvent.memberRemoved
          : ChatChannelEvent.memberSet,
      actorId: actor,
      payload: permissions == null
          ? '{"userId":$userId,"name":"u$userId"}'
          : '{"userId":$userId,"name":"u$userId","permissions":[$names]}',
      createdAt: DateTime.utc(2026),
    );
    quark.events.add(event);
    return event;
  }

  test('adding a member fills their grant without any event', () async {
    // #2624: the account that adds a member shares the key as soon as the
    // Quark accepts the change, not when chat_key_needed reaches it.
    publish(1);
    final alice = quark.client(1);
    await alice.ensureKeys(_channel);
    publish(3);
    final permissions = ChatPermissionPreset.member.permissions;

    await alice.signMemberChange(
      memberEvent(3, permissions),
      userId: 3,
      permissions: permissions,
    );

    expect(quark.grants.containsKey((1, 3)), isTrue);
    expect(alice.verifyEvent(quark.events.last), isTrue);
    final carol = quark.client(3);
    expect(await carol.ensureKeys(_channel), isFalse);
    sameKey(alice, carol, 1);
  });

  test('leaving a channel asks nothing more of its keys', () async {
    publish(1);
    publish(2);
    final alice = quark.client(1);
    await alice.ensureKeys(_channel);
    var fetches = 0;
    final bob = ChatChannelKeysController(
      identity: () => quark.members[2],
      crypto: () => crypto,
      userId: () => 2,
      listChannels: () async => const [],
      putChannelKeys: (_, _) async => null,
      fetchKeys: (_) async {
        fetches++;
        throw StateError('bob is no longer a member');
      },
      signEvent: (_, _, _) async {},
    );

    await bob.signMemberChange(memberEvent(2, null, actor: 2), userId: 2);

    expect(fetches, 0);
  });

  test('events sign and verify, and a tampered one does not', () async {
    publish(1);
    final alice = quark.client(1);
    await alice.ensureKeys(_channel);
    final signed = quark.events.single;
    final tampered = ChatChannelEvent(
      id: signed.id,
      channelId: signed.channelId,
      kind: signed.kind,
      actorId: signed.actorId,
      payload: '{"version":9}',
      createdAt: signed.createdAt,
      signature: signed.signature,
      signerSignKey: signed.signerSignKey,
    );

    expect(alice.verifyEvent(signed), isTrue);
    expect(alice.verifyEvent(tampered), isFalse);
    await expectLater(
      alice.signEvent(
        ChatChannelEvent(
          id: 99,
          channelId: _channel,
          kind: ChatChannelEvent.memberSet,
          actorId: 2,
          payload: '{}',
          createdAt: DateTime.utc(2026),
        ),
      ),
      throwsArgumentError,
    );
  });

  test(
    'an admin regenerates a stuck channel and grants everyone with keys',
    () async {
      publish(1);
      final alice = quark.client(1);
      await alice.ensureKeys(_channel);
      publish(2);
      publish(3);
      final admin = quark.client(3);

      expect(await admin.ensureKeys(_channel), isTrue);
      expect(
        quark.current,
        1,
        reason: 'waiting must not use the ordinary route',
      );

      await admin.regenerate(_channel);

      expect(quark.current, 2);
      expect(admin.isWaiting(_channel), isFalse);
      expect(admin.verifyEvent(quark.events.last), isTrue);
      expect(quark.grants.containsKey((2, 1)), isTrue);
      expect(quark.grants.containsKey((2, 2)), isTrue);
      expect(quark.grants.containsKey((1, 2)), isFalse);
      expect(quark.grants.containsKey((1, 3)), isFalse);

      final bob = quark.client(2);
      expect(await bob.ensureKeys(_channel), isFalse);
      expect(bob.keyFor(_channel, 1), isNull);
      sameKey(admin, bob, 2);
    },
  );

  // #2949: in an anonymous channel the Quark names everyone by pseudonym,
  // so a client binds its selfId where it would bind its account id, and
  // seals and signs with its channel identity, never its account's.
  test('an anonymous channel binds and signs the pseudonym', () async {
    const alicePseudonym = -11, bobPseudonym = -12;
    enroll(alicePseudonym);
    enroll(bobPseudonym);
    final alice = quark.client(alicePseudonym, account: 1);
    final aliceAccount = quark.members[alicePseudonym]!;
    final aliceHere = crypto.channelIdentity(aliceAccount, _channel);

    expect(await alice.ensureKeys(_channel), isFalse);
    expect(alice.selfIdIn(_channel), alicePseudonym);
    expect(
      quark.published[alicePseudonym]!.signPublicKey,
      aliceHere.sign.publicKey,
      reason: 'she published her channel keys, not her account keys',
    );
    final own = quark.grants[(1, alicePseudonym)]!;
    final ownMessage = crypto.grantMessage(
      channelId: _channel,
      version: 1,
      userId: alicePseudonym,
      sealedKey: own.sealedKey,
    );
    expect(
      crypto.verify(ownMessage, own.signature, aliceHere.sign.publicKey),
      isTrue,
      reason: 'her own grant is signed over her pseudonym with her channel key',
    );
    expect(
      crypto.verify(ownMessage, own.signature, aliceAccount.sign.publicKey),
      isFalse,
    );
    expect(crypto.openSealed(own.sealedKey, aliceHere), hasLength(32));
    final created = quark.events.single;
    expect(created.actorId, alicePseudonym);
    expect(created.signerSignKey, aliceHere.sign.publicKey);
    expect(alice.verifyEvent(created), isTrue);
    expect(
      quark.grants.containsKey((1, bobPseudonym)),
      isFalse,
      reason: 'bob is not pending until his app publishes channel keys',
    );

    final bob = quark.client(bobPseudonym, account: 2);
    expect(await bob.ensureKeys(_channel), isTrue);
    await alice.ensureKeys(_channel);
    final bobHere = crypto.channelIdentity(
      quark.members[bobPseudonym]!,
      _channel,
    );
    final toBob = quark.grants[(1, bobPseudonym)]!;
    expect(crypto.openSealed(toBob.sealedKey, bobHere), hasLength(32));
    expect(
      () => crypto.openSealed(toBob.sealedKey, quark.members[bobPseudonym]!),
      throwsA(anything),
      reason: 'the grant is sealed to his channel key',
    );
    expect(await bob.ensureKeys(_channel), isFalse);
    sameKey(alice, bob, 1);

    await alice.signEvent(memberEvent(bobPseudonym, {}, actor: alicePseudonym));
    expect(quark.puts, {alicePseudonym: 1, bobPseudonym: 1});

    await expectLater(
      alice.signEvent(
        ChatChannelEvent(
          id: 99,
          channelId: _channel,
          kind: ChatChannelEvent.memberSet,
          actorId: 1,
          payload: '{}',
          createdAt: DateTime.utc(2026),
        ),
      ),
      throwsArgumentError,
      reason: 'an event naming her account id is not hers here',
    );
  });

  test('a channel list publishes keys for its anonymous channels', () async {
    const alicePseudonym = -11;
    enroll(alicePseudonym);
    final alice = quark.client(alicePseudonym, account: 1);

    alice.rememberChannels([
      const ChatChannel(
        id: _channel,
        name: 'c',
        anonymous: true,
        selfId: alicePseudonym,
      ),
    ]);
    await Future<void>.delayed(Duration.zero);

    expect(quark.puts, {alicePseudonym: 1});
    await alice.ensureKeys(_channel);
    expect(quark.puts, {alicePseudonym: 1}, reason: 'once per session');
  });

  test('an admin outside an anonymous channel signs its member change, '
      'and regenerates over its pseudonym once in it', () async {
    const alicePseudonym = -11, adminPseudonym = -13;
    enroll(alicePseudonym);
    enroll(adminPseudonym);
    final alice = quark.client(alicePseudonym, account: 1);
    await alice.ensureKeys(_channel);
    quark.unlisted.add(adminPseudonym);
    final admin = quark.client(adminPseudonym, account: 3);
    final adminHere = crypto.channelIdentity(
      quark.members[adminPseudonym]!,
      _channel,
    );
    final permissions = ChatPermissionPreset.member.permissions;

    // The admin adds itself: the Quark's member_set names its pseudonym as
    // actor and target, which only publishing keys tells it.
    await admin.signMemberChange(
      memberEvent(adminPseudonym, permissions, actor: adminPseudonym),
      userId: adminPseudonym,
      permissions: permissions,
    );
    final added = quark.events.last;
    expect(added.signature, isNotNull);
    expect(added.signerSignKey, adminHere.sign.publicKey);
    expect(admin.verifyEvent(added), isTrue);
    expect(admin.selfIdIn(_channel), adminPseudonym);

    quark.unlisted.remove(adminPseudonym);
    await admin.regenerate(_channel);

    final own = quark.grants[(2, adminPseudonym)]!;
    expect(
      crypto.verify(
        crypto.grantMessage(
          channelId: _channel,
          version: 2,
          userId: adminPseudonym,
          sealedKey: own.sealedKey,
        ),
        own.signature,
        adminHere.sign.publicKey,
      ),
      isTrue,
      reason: 'the regenerated grant is signed over the pseudonym',
    );
    expect(quark.events.last.actorId, adminPseudonym);
    expect(admin.verifyEvent(quark.events.last), isTrue);
    expect(quark.puts[adminPseudonym], 1);
  });

  group('with the Quark out of reach (#5430)', () {
    /// A read cache for [identity], open, over [storage].
    Future<ChatReadCacheController> cacheFor(
      ChatIdentity identity,
      MemoryChatReadCacheStorage storage, {
      required int userId,
    }) => openReadCache(
      crypto,
      FakeChatIdentity(identity),
      storage,
      userId: userId,
    );

    test('a channel opened before opens from its kept grants, every version, '
        'and asks the Quark for nothing it can\'t answer', () async {
      publish(1);
      publish(2);
      final storage = MemoryChatReadCacheStorage();
      final cache = await cacheFor(quark.members[2]!, storage, userId: 2);
      final alice = quark.client(1);
      await alice.ensureKeys(_channel);
      quark.rotationNeeded = true;
      await alice.ensureKeys(_channel);
      final online = quark.client(2, readCache: cache);
      expect(await online.ensureKeys(_channel), isFalse);
      final v1 = online.keyFor(_channel, 1)!.extractBytes();
      cache.saveChannels(const [ChatChannel(id: _channel, name: 'c')]);
      await cache.flush();
      online.dispose();
      expect(
        latin1.decode(storage.files[('https://quark.local', 2, 'keys_7')]!),
        isNot(contains('sealedKey')),
        reason: 'the grants are sealed again on disk',
      );

      quark.offline = true;
      final bob = quark.client(2, readCache: cache);
      expect(await bob.ensureKeys(_channel), isFalse);
      expect(bob.currentVersion(_channel), 2);
      expect(bob.keyFor(_channel, 1)!.extractBytes(), v1);
      expect(bob.keyFor(_channel, 2), isNotNull);
      expect(bob.isWaiting(_channel), isFalse);
      expect(quark.rejected, isEmpty);
      bob.dispose();
      cache.dispose();
    });

    test('a kept grant is verified again: a forged one stays unopened and is '
        'not handed back', () async {
      publish(1);
      publish(2);
      final storage = MemoryChatReadCacheStorage();
      final cache = await cacheFor(quark.members[2]!, storage, userId: 2);
      await quark.client(1).ensureKeys(_channel);
      final real = quark.grants[(1, 2)]!;
      cache
        ..saveChannels(const [ChatChannel(id: _channel, name: 'c')])
        ..saveKeys(
          _channel,
          ChatChannelKeys(
            currentVersion: 1,
            versions: const [1],
            grants: [
              ChatKeyGrant(
                version: 1,
                userId: 2,
                sealedKey: real.sealedKey,
                grantedBy: 1,
                granterSignKey: real.granterSignKey,
                signature: Uint8List(real.signature.length),
              ),
            ],
            rotationNeeded: false,
          ),
        );
      quark.offline = true;
      final bob = quark.client(2, readCache: cache);

      expect(await bob.ensureKeys(_channel), isTrue);
      expect(bob.keyFor(_channel, 1), isNull);
      expect(quark.rejected, isEmpty);
      bob.dispose();
      cache.dispose();
    });

    test('with nothing kept it fails as out of reach', () async {
      publish(2);
      final storage = MemoryChatReadCacheStorage();
      final cache = await cacheFor(quark.members[2]!, storage, userId: 2);
      quark.offline = true;
      final bob = quark.client(2, readCache: cache);

      await expectLater(
        bob.ensureKeys(_channel),
        throwsA(isA<http.ClientException>()),
      );
      bob.dispose();
      cache.dispose();
    });

    test('an anonymous channel opens from kept grants with the identity '
        'derived on the device', () async {
      const alicePseudonym = -11;
      enroll(alicePseudonym);
      final storage = MemoryChatReadCacheStorage();
      final cache = await cacheFor(
        quark.members[alicePseudonym]!,
        storage,
        userId: 1,
      );
      final online = quark.client(alicePseudonym, account: 1, readCache: cache);
      expect(await online.ensureKeys(_channel), isFalse);
      final key = online.keyFor(_channel, 1)!.extractBytes();
      // She made version 1, so her grant is read back before it is kept.
      await Future<void>.delayed(Duration.zero);
      cache.saveChannels(const [
        ChatChannel(
          id: _channel,
          name: 'c',
          anonymous: true,
          selfId: alicePseudonym,
        ),
      ]);
      await cache.flush();
      online.dispose();
      final puts = quark.puts[alicePseudonym];

      quark.offline = true;
      final alice = quark.client(alicePseudonym, account: 1, readCache: cache);
      expect(await alice.ensureKeys(_channel), isFalse);
      expect(alice.selfIdIn(_channel), alicePseudonym);
      expect(alice.keyFor(_channel, 1)!.extractBytes(), key);
      expect(quark.puts[alicePseudonym], puts, reason: 'nothing published');
      alice.dispose();
      cache.dispose();
    });
  });

  test('a locked chat refuses to fetch keys', () async {
    final locked = quark.client(1);
    await expectLater(locked.ensureKeys(_channel), throwsStateError);
  });

  group('identity key pinning and substitution defense (#2748)', () {
    ChatIdentityTrustStore memoryTrustStore(int selfId) =>
        trustStoreFor(selfId);

    test(
      'refuses to seal or upload a grant when the Quark substitutes a '
      'verified member\'s kemPublicKey, then grants after re-verification',
      () async {
        publish(1);
        publish(2);
        publish(3);
        final aliceTrust = memoryTrustStore(1);
        await aliceTrust.markVerified(2, quark.published[2]!);
        final alice = quark.client(1, trustStore: aliceTrust);

        // The Quark substitutes Mallory's kemPublicKey in place of Bob's.
        final mallory = crypto.generateIdentity();
        quark.published[2] = mallory.publicKeys;

        var notifications = 0;
        alice.addListener(() => notifications++);

        expect(await alice.ensureKeys(_channel), isFalse);

        // No grant uploaded for Bob; Carol (unaffected) still receives hers.
        expect(quark.grants.containsKey((1, 2)), isFalse);
        expect(quark.grants.containsKey((1, 3)), isTrue);
        expect(alice.hasKeyMismatch(_channel), isTrue);
        expect(alice.keyMismatchesIn(_channel), {2});
        expect(aliceTrust.statusFor(2), ChatMemberTrustStatus.changed);
        expect(notifications, greaterThan(0));

        // After Alice explicitly re-verifies Bob's new keys (e.g. recovery),
        // mismatch clears and ensureKeys seals and uploads the grant.
        await aliceTrust.markVerified(2, mallory.publicKeys);
        expect(alice.hasKeyMismatch(_channel), isFalse);
        expect(alice.keyMismatchesIn(_channel), isEmpty);

        await alice.ensureKeys(_channel);
        expect(quark.grants.containsKey((1, 2)), isTrue);
        expect(
          crypto.openSealed(quark.grants[(1, 2)]!.sealedKey, mallory),
          alice.keyFor(_channel, 1)!.extractBytes(),
        );
      },
    );

    test('refuses to grant on key rotation when a TOFU-pinned member\'s '
        'kemPublicKey changes', () async {
      publish(1);
      publish(2);
      final aliceTrust = memoryTrustStore(1);
      final alice = quark.client(1, trustStore: aliceTrust);

      // First grant TOFU-pins Bob's original kemPublicKey.
      await alice.ensureKeys(_channel);
      expect(quark.grants.containsKey((1, 2)), isTrue);
      expect(aliceTrust.statusFor(2), ChatMemberTrustStatus.unverified);

      // Quark rotates key and substitutes Bob's kemPublicKey.
      final substituted = crypto.generateIdentity();
      quark.published[2] = substituted.publicKeys;
      quark.rotationNeeded = true;

      await alice.ensureKeys(_channel);
      expect(quark.current, 2);
      expect(quark.grants.containsKey((2, 2)), isFalse);
      expect(alice.keyMismatchesIn(_channel), {2});
      expect(aliceTrust.statusFor(2), ChatMemberTrustStatus.changed);
    });

    test(
      'refuses to accept a grant whose granterSignKey differs from a verified '
      'granter\'s pinned key',
      () async {
        publish(1);
        publish(2);
        final bobTrust = memoryTrustStore(2);
        await bobTrust.markVerified(1, quark.published[1]!);

        // Quark serves a grant claiming grantedBy=1, validly signed by Mallory
        // with Mallory's own granterSignKey substituted in.
        final mallory = crypto.generateIdentity();
        final fakeChannelKey = crypto.newChannelKey();
        final sealedToBob = crypto.seal(
          fakeChannelKey.extractBytes(),
          quark.members[2]!.kem.publicKey,
        );
        quark.current = 1;
        quark.grants[(1, 2)] = ChatKeyGrant(
          version: 1,
          userId: 2,
          sealedKey: sealedToBob,
          grantedBy: 1,
          granterSignKey: mallory.sign.publicKey,
          signature: crypto.sign(
            crypto.grantMessage(
              channelId: _channel,
              version: 1,
              userId: 2,
              sealedKey: sealedToBob,
            ),
            mallory,
          ),
        );

        final bob = quark.client(2, trustStore: bobTrust);
        expect(await bob.ensureKeys(_channel), isTrue);
        expect(bob.isWaiting(_channel), isTrue);
        expect(bob.keyFor(_channel, 1), isNull);
        expect(bob.hasKeyMismatch(_channel), isTrue);
        expect(bob.keyMismatchesIn(_channel), {1});
        expect(bobTrust.statusFor(1), ChatMemberTrustStatus.changed);
        expect(
          quark.rejected,
          isEmpty,
          reason: 'must not reject-loop on a key mismatch',
        );

        // Once Bob re-verifies the new key (matching what the Quark publishes),
        // ensureKeys opens the grant and clears the mismatch.
        quark.published[1] = mallory.publicKeys;
        await bobTrust.markVerified(1, mallory.publicKeys);
        expect(await bob.ensureKeys(_channel), isFalse);
        expect(bob.keyFor(_channel, 1), isNotNull);
        expect(bob.hasKeyMismatch(_channel), isFalse);
      },
    );

    test(
      'verifyEvent rejects a signed event whose signerSignKey mismatches the '
      'actor\'s pinned signing key',
      () async {
        publish(1);
        final bobTrust = memoryTrustStore(2);
        await bobTrust.markVerified(1, quark.published[1]!);
        final bob = quark.client(2, trustStore: bobTrust);

        final mallory = crypto.generateIdentity();
        final payload = '{"version":1}';
        final sig = crypto.sign(
          crypto.eventMessage(
            channelId: _channel,
            eventId: 1,
            actorId: 1,
            kind: ChatChannelEvent.keyCreated,
            payload: payload,
          ),
          mallory,
        );
        final forgedEvent = ChatChannelEvent(
          id: 1,
          channelId: _channel,
          kind: ChatChannelEvent.keyCreated,
          actorId: 1,
          payload: payload,
          createdAt: DateTime.utc(2026),
          signature: sig,
          signerSignKey: mallory.sign.publicKey,
        );

        expect(bob.verifyEvent(forgedEvent), isFalse);
      },
    );
  });
}
