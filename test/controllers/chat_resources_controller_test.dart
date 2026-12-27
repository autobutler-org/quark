import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_resources_controller.dart';
import 'package:quark/models/chat_channel_resource.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Pure-Dart unit tests for [ChatResourcesController] and `ChatCrypto` resource
/// sealing (#5538): E2EE sealing and Ed25519 signature verification, waiting
/// for channel key -> automatic in-place decrypt, open-time permission checks
/// (accessible routes vs 403/404 unavailable without path leaks), optimistic
/// non-destructive remove with rollback, 25-resource cap routing, and live
/// `chat_resources_changed` SSE reconciliation.
void main() {
  final createdAt = DateTime.utc(2026, 9, 25, 10);

  ChatChannelResource stored(
    int id,
    ChatChannelResourcePayload payload, {
    int channelId = 7,
    int addedBy = 3,
    String addedByName = 'ada',
    int keyVersion = 1,
    bool signed = true,
  }) => ChatChannelResource(
    id: id,
    channelId: channelId,
    addedBy: addedBy,
    addedByName: addedByName,
    keyVersion: keyVersion,
    ciphertext: payload.encode(),
    nonce: Uint8List(24),
    signature: signed ? Uint8List(64) : null,
    signingPubKey: signed ? Uint8List(32) : null,
    createdAt: createdAt,
  );

  late Map<int, List<ChatChannelResource>> server;
  late Set<(int, int)> missingKeys;
  late Set<int> tamperedSignatureIds;
  late List<int> keysAsked;
  late List<String> calls;
  late Map<String, Object> statResults;
  late List<PhotoAlbum> albums;
  late StreamController<FileEvent> events;
  late ChangeNotifier keys;
  Object? failNext;
  int nextId = 50;

  ChatResourcesController buildController() => ChatResourcesController(
    listResources: (channelId) async {
      final err = failNext;
      failNext = null;
      if (err != null) throw err;
      return (
        resources: List<ChatChannelResource>.of(server[channelId] ?? const []),
        maxResources: ChatResourcesController.defaultMaxResources,
      );
    },
    addResource:
        (
          channelId, {
          required keyVersion,
          required ciphertext,
          required nonce,
          signature,
          signingPubKey,
        }) async {
          calls.add('add $channelId:v$keyVersion');
          final err = failNext;
          failNext = null;
          if (err != null) throw err;
          final list = server[channelId] ?? <ChatChannelResource>[];
          if (list.length >= ChatResourcesController.defaultMaxResources) {
            throw const ApiException(409, 'add');
          }
          final entry = ChatChannelResource(
            id: ++nextId,
            channelId: channelId,
            addedBy: 3,
            addedByName: 'ada',
            keyVersion: keyVersion,
            ciphertext: ciphertext,
            nonce: nonce,
            signature: signature,
            signingPubKey: signingPubKey,
            createdAt: createdAt,
          );
          server[channelId] = [entry, ...list];
          return entry;
        },
    removeResource: (channelId, resourceId) async {
      calls.add('remove $channelId:$resourceId');
      final err = failNext;
      failNext = null;
      if (err != null) throw err;
      server[channelId] = [
        for (final r in server[channelId] ?? const [])
          if (r.id != resourceId) r,
      ];
    },
    ensureKeys: (channelId) async {
      keysAsked.add(channelId);
      return true;
    },
    sealPayload: (_, plaintext) async => (
      keyVersion: 1,
      nonce: Uint8List.fromList(List.filled(24, 7)),
      ciphertext: plaintext,
      signature: Uint8List.fromList(List.filled(64, 9)),
      signingPubKey: Uint8List.fromList(List.filled(32, 5)),
    ),
    openPayload: (r) {
      if (missingKeys.contains((r.channelId, r.keyVersion))) {
        return (plain: null, verified: false);
      }
      final verified =
          r.signature != null &&
          r.signingPubKey != null &&
          !tamperedSignatureIds.contains(r.id);
      return (plain: r.ciphertext, verified: verified);
    },
    checkFileAccess: (path, {serial}) async {
      calls.add('stat $path${serial == null ? '' : '@$serial'}');
      final outcome = statResults[path];
      if (outcome is Exception) throw outcome;
      if (outcome is ({bool isDir, String fileType, String name})) {
        return outcome;
      }
      return (
        isDir: !path.contains('.'),
        fileType: 'generic',
        name: path.split('/').last,
      );
    },
    listAlbums: ({tree = false}) async {
      calls.add('albums');
      return albums;
    },
    isUnlocked: () => true,
    keyChanges: keys,
    events: events.stream,
  );

  FileEvent event(String kind, Map<String, Object?> data) =>
      FileEvent(kind: kind, path: '', data: jsonDecode(jsonEncode(data)));

  setUp(() {
    nextId = 50;
    server = {
      7: [
        stored(
          2,
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.sheet,
            path: 'Household/Budget.qsheet',
            label: 'Budget',
          ),
        ),
        stored(
          1,
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.doc,
            path: 'users/ada/Taxes.qdoc',
            label: 'Taxes',
          ),
          signed: false,
        ),
      ],
    };
    missingKeys = {};
    tamperedSignatureIds = {};
    keysAsked = [];
    calls = [];
    statResults = {};
    albums = [
      PhotoAlbum(
        id: 12,
        name: 'Summer Cabin',
        createdAt: createdAt,
        updatedAt: createdAt,
        itemCount: 18,
      ),
    ];
    events = StreamController<FileEvent>.broadcast();
    keys = ChangeNotifier();
    failNext = null;
  });

  tearDown(() => events.close());

  test(
    'loads decrypted items, marks unsigned/mismatched items isUnverified, and attaches new items',
    () async {
      final c = buildController()..setChannel(7, loadNow: false);
      addTearDown(c.dispose);

      await c.load();
      expect(c.count, 2);
      expect(c.isUnverified(2), isFalse);
      expect(c.isUnverified(1), isTrue);

      tamperedSignatureIds.add(2);
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      keys.notifyListeners();
      expect(c.isUnverified(2), isTrue);

      tamperedSignatureIds.clear();
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      keys.notifyListeners();
      expect(c.isUnverified(2), isFalse);

      final created = await c.attach(
        const ChatChannelResourcePayload(
          kind: ChatChannelResourceKind.album,
          albumId: 12,
          label: 'Summer Cabin',
        ),
      );
      expect(c.count, 3);
      expect(c.payloadOf(created.id)?.label, 'Summer Cabin');
      final items = c.items(addedByName: (_, fallback) => fallback);
      expect(items.first.kind, ChatChannelResourceKind.album);
      expect(items.first.subtitle, 'Photo album · Added by ada');
    },
  );

  test(
    'waiting for channel key marks items isLocked and decrypts automatically when key arrives',
    () async {
      missingKeys = {(7, 1)};
      final c = buildController()..setChannel(7, loadNow: false);
      addTearDown(c.dispose);

      await c.load();
      expect(keysAsked, [7]);
      expect(c.isWaitingForKey(2), isTrue);
      final lockedItems = c.items(addedByName: (_, fallback) => fallback);
      expect(lockedItems.first.isLocked, isTrue);
      expect(lockedItems.first.kind, ChatChannelResourceKind.locked);

      // Channel key version 1 arrives.
      missingKeys = {};
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      keys.notifyListeners();

      expect(c.isWaitingForKey(2), isFalse);
      final unlockedItems = c.items(addedByName: (_, fallback) => fallback);
      expect(unlockedItems.first.isLocked, isFalse);
      expect(unlockedItems.first.label, 'Budget');
    },
  );

  test(
    'open-time permission check resolves accessible routes and marks 403/404 unavailable without leaking paths',
    () async {
      server[7] = [
        stored(
          10,
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.sheet,
            path: 'Household/Budget.qsheet',
            label: 'Budget',
          ),
        ),
        stored(
          11,
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.doc,
            path: 'users/ada/PrivateTaxes.qdoc',
            label: 'Taxes',
          ),
        ),
        stored(
          12,
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.folder,
            path: 'Household/Manuals',
            label: 'Manuals',
          ),
        ),
        stored(
          13,
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.album,
            albumId: 12,
            label: 'Summer Cabin',
          ),
        ),
        stored(
          14,
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.album,
            albumId: 999,
            label: 'Revoked Album',
          ),
        ),
      ];
      statResults['users/ada/PrivateTaxes.qdoc'] = const FilesRequestException(
        statusCode: 403,
        message: 'Forbidden',
      );

      final c = buildController()..setChannel(7, loadNow: false);
      addTearDown(c.dispose);
      await c.load();

      final granted = {AppId.files, AppId.docs, AppId.sheets, AppId.photos};
      expect(
        await c.resolveOpenRoute(10, from: '/chat/7', grantedApps: granted),
        AppRoutes.sheetFile('Household/Budget.qsheet', from: '/chat/7'),
      );
      expect(
        await c.resolveOpenRoute(12, grantedApps: granted),
        AppRoutes.filesPath('Household/Manuals'),
      );
      expect(
        await c.resolveOpenRoute(13, grantedApps: granted),
        AppRoutes.photosAlbum('Summer Cabin'),
      );

      // Inaccessible file (403) marks unavailable and leaks no path.
      Object? fileErr;
      try {
        await c.resolveOpenRoute(11, grantedApps: granted);
      } catch (e) {
        fileErr = e;
      }
      expect(fileErr, isA<ChatResourceUnavailableException>());
      expect(c.isUnavailable(11), isTrue);
      final userCopy = Errors.chatResource(fileErr, 'open the resource');
      expect(userCopy, Errors.chatResourceUnavailable);
      expect(userCopy.contains('PrivateTaxes'), isFalse);

      // Inaccessible or deleted album marks unavailable.
      await expectLater(
        c.resolveOpenRoute(14, grantedApps: granted),
        throwsA(isA<ChatResourceUnavailableException>()),
      );
      expect(c.isUnavailable(14), isTrue);
    },
  );

  test(
    'non-destructive remove rolls back on refusal, enforces 25-cap, and reconciles chat_resources_changed',
    () async {
      final c = buildController()..setChannel(7, loadNow: false);
      addTearDown(c.dispose);
      await c.load();

      await c.remove(2);
      expect(c.count, 1);
      // Only removeResource was called — no file or album delete calls.
      expect(calls, ['remove 7:2']);

      failNext = const ApiException(403, 'remove');
      await expectLater(c.remove(1), throwsA(isA<ApiException>()));
      expect(c.find(1), isNotNull);

      // 25-resource cap routes through Errors.chatResource.
      server[7] = [
        for (var i = 1; i <= 25; i++)
          stored(
            i,
            ChatChannelResourcePayload(
              kind: ChatChannelResourceKind.file,
              path: 'shared/item-$i.pdf',
              label: 'Item $i',
            ),
          ),
      ];
      await c.load();
      expect(c.isAtCapacity, isTrue);

      Object? capErr;
      try {
        await c.attach(
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.file,
            path: 'shared/item-26.pdf',
            label: 'Item 26',
          ),
        );
      } catch (e) {
        capErr = e;
      }
      expect(
        Errors.chatResource(capErr, 'attach the resource'),
        Errors.chatResourceLimitReached,
      );

      // Remote remove event drops item 1 immediately.
      events.add(
        event('chat_resources_changed', {
          'channelId': 7,
          'resourceId': 1,
          'added': false,
        }),
      );
      await pumpEventQueue();
      expect(c.find(1), isNull);

      // Remote add event reloads the active channel's list.
      server[7] = [
        stored(
          77,
          const ChatChannelResourcePayload(
            kind: ChatChannelResourceKind.folder,
            path: 'Household',
            label: 'Household',
          ),
        ),
      ];
      events.add(
        event('chat_resources_changed', {
          'channelId': 7,
          'resourceId': 77,
          'added': true,
        }),
      );
      await pumpEventQueue();
      expect(c.find(77), isNotNull);
      expect(c.payloadOf(77)?.label, 'Household');
    },
  );

  test(
    'ChatCrypto encryptResource, decryptResource, and resourceSignMessage bind channelId and keyVersion',
    () async {
      final crypto = await ChatCrypto.load();
      final identity = crypto.generateIdentity();
      final key = crypto.newChannelKey();
      addTearDown(() {
        identity.dispose();
        key.dispose();
      });

      const original = ChatChannelResourcePayload(
        kind: ChatChannelResourceKind.sheet,
        path: 'Household/Poll Results.qsheet',
        label: 'Poll Results',
      );
      final sealed = crypto.encryptResource(
        original.encode(),
        key,
        channelId: 7,
        keyVersion: 2,
      );
      final signMsg = crypto.resourceSignMessage(
        channelId: 7,
        keyVersion: 2,
        nonce: sealed.nonce,
        ciphertext: sealed.ciphertext,
      );
      final sig = crypto.sign(signMsg, identity);
      expect(crypto.verify(signMsg, sig, identity.sign.publicKey), isTrue);

      final opened = crypto.decryptResource(
        ciphertext: sealed.ciphertext,
        nonce: sealed.nonce,
        key: key,
        channelId: 7,
        keyVersion: 2,
      );
      final decoded = ChatChannelResourcePayload.tryDecode(opened)!;
      expect(decoded.kind, ChatChannelResourceKind.sheet);
      expect(decoded.path, 'Household/Poll Results.qsheet');
      expect(decoded.label, 'Poll Results');

      // Wrong channelId or keyVersion fails AAD authentication.
      expect(
        () => crypto.decryptResource(
          ciphertext: sealed.ciphertext,
          nonce: sealed.nonce,
          key: key,
          channelId: 8,
          keyVersion: 2,
        ),
        throwsA(anything),
      );
    },
  );
}
