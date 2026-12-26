import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/services/chat_collapsed_areas_store.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_chat.dart';

void main() {
  tearDown(() {
    ChatController.clearSessionDrafts();
    SharedPreferencesCollapsedAreasKeyValue.clearFallback();
  });

  test(
    'loads areas alongside channels and reloads on chat_areas_changed',
    () async {
      final chat = FakeChat(
        areas: const [
          ChatChannelArea(id: 10, name: 'Kitchen', position: 0),
          ChatChannelArea(id: 20, name: 'Garden', position: 1),
        ],
        channels: [
          const ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
          ),
          ChatChannel(
            id: 2,
            name: 'recipes',
            permissions: ownerSet,
            areaId: 10,
          ),
        ],
      );
      addTearDown(chat.controller.dispose);

      chat.controller.select('general');
      await chat.controller.refresh();

      expect(chat.controller.canManageAreas, isTrue);
      expect(
        chat.controller.areaItems.map((a) => '${a.id}:${a.name}').toList(),
        ['10:Kitchen', '20:Garden'],
      );
      expect(
        chat.controller.channelItems
            .map((c) => '${c.name}:${c.areaId}')
            .toList(),
        ['general:null', 'recipes:10'],
      );

      chat.areas = const [
        ChatChannelArea(id: 20, name: 'Backyard', position: 0),
        ChatChannelArea(id: 10, name: 'Kitchen', position: 1),
      ];
      chat.events.add(const FileEvent(kind: 'chat_areas_changed', path: ''));
      await Future<void>.delayed(Duration.zero);

      expect(
        chat.controller.areaItems.map((a) => '${a.id}:${a.name}').toList(),
        ['20:Backyard', '10:Kitchen'],
      );
    },
  );

  test(
    'hides empty or inaccessible areas from ordinary readers while showing them to managers',
    () async {
      final readerChat = FakeChat(
        areas: const [
          ChatChannelArea(id: 10, name: 'Kitchen', position: 0),
          ChatChannelArea(id: 20, name: 'Parents', position: 1),
        ],
        channels: const [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
          ),
          ChatChannel(
            id: 2,
            name: 'recipes',
            permissions: memberSet,
            areaId: 10,
          ),
        ],
      );
      addTearDown(readerChat.controller.dispose);

      readerChat.controller.select('general');
      await readerChat.controller.refresh();

      expect(readerChat.controller.canManageAreas, isFalse);
      expect(readerChat.controller.areaItems.map((a) => a.name).toList(), [
        'Kitchen',
      ]);

      final managerChat = FakeChat(
        isAdmin: true,
        areas: const [
          ChatChannelArea(id: 10, name: 'Kitchen', position: 0),
          ChatChannelArea(id: 20, name: 'Empty Area', position: 1),
        ],
        channels: const [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
          ),
        ],
      );
      addTearDown(managerChat.controller.dispose);

      managerChat.controller.select('general');
      await managerChat.controller.refresh();

      expect(managerChat.controller.canManageAreas, isTrue);
      expect(managerChat.controller.areaItems.map((a) => a.name).toList(), [
        'Kitchen',
        'Empty Area',
      ]);
    },
  );

  test(
    'persists collapsed areas per normalized host and accountId without touching unloaded platform prefs',
    () async {
      // 1. In-memory storage verifies host + account isolation and wipe helpers.
      final memory = MemoryCollapsedAreasKeyValue();
      final store = ChatCollapsedAreasStore(storage: memory);

      await store.write('https://Home.Local:8443/', 7, {10, 20});
      await store.write('https://home.local:8443', 8, {30});
      await store.write('https://cabin.local', 7, {40});

      expect(store.readSync('https://home.local:8443', 7), {10, 20});
      expect(store.readSync('https://home.local:8443/', 8), {30});
      expect(store.readSync('https://cabin.local/', 7), {40});

      await store.forget('https://home.local:8443', 7);
      expect(store.readSync('https://home.local:8443', 7), isEmpty);
      expect(store.readSync('https://home.local:8443', 8), {30});

      await store.forgetHost('https://home.local:8443/');
      expect(store.readSync('https://home.local:8443', 8), isEmpty);
      expect(store.readSync('https://cabin.local', 7), {40});

      // 2. Default SharedPreferences adapter works both when unloaded (fallback,
      // no MissingPluginException) and when backed by a loaded SharedPreferences.
      const unloadedStore = ChatCollapsedAreasStore();
      await unloadedStore.write('https://quark.local', 7, {99});
      expect(unloadedStore.readSync('https://quark.local/', 7), {99});
      await unloadedStore.forget('https://quark.local', 7);
      expect(unloadedStore.readSync('https://quark.local', 7), isEmpty);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final prefsStore = ChatCollapsedAreasStore(
        storage: SharedPreferencesCollapsedAreasKeyValue(() => prefs),
      );
      await prefsStore.write('https://quark.local', 7, {12});
      expect(prefsStore.readSync('https://quark.local/', 7), {12});
      await prefsStore.forget('https://quark.local', 7);
      expect(prefsStore.readSync('https://quark.local', 7), isEmpty);
    },
  );

  test(
    'creates, renames, reorders, moves channels, and deletes areas without deleting channels',
    () async {
      final store = ChatCollapsedAreasStore(
        storage: MemoryCollapsedAreasKeyValue(),
      );
      final chat = FakeChat(
        collapsedAreasStore: store,
        channels: [
          const ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
          ),
          ChatChannel(id: 2, name: 'recipes', permissions: ownerSet),
        ],
      );
      addTearDown(chat.controller.dispose);

      chat.controller.select('2');
      await chat.controller.refresh();

      final kitchen = await chat.controller.createArea('Kitchen');
      final garden = await chat.controller.createArea('Garden');
      expect(kitchen?.name, 'Kitchen');
      expect(garden?.name, 'Garden');
      expect(chat.controller.areaItems.map((a) => a.name).toList(), [
        'Kitchen',
        'Garden',
      ]);

      // Duplicate rename maps to Errors.chatAreaNameTaken via Errors.chatArea.
      final duplicateOk = await chat.controller.renameArea(
        garden!.id,
        'kitchen',
      );
      expect(duplicateOk, isFalse);
      expect(
        Errors.chatArea(chat.controller.saveError, 'rename the area'),
        Errors.chatAreaNameTaken,
      );

      expect(await chat.controller.renameArea(garden.id, 'Outdoors'), isTrue);
      expect(await chat.controller.moveArea(garden.id, -1), isTrue);
      expect(chat.controller.areaItems.map((a) => a.name).toList(), [
        'Outdoors',
        'Kitchen',
      ]);

      // Move #recipes into Kitchen, then collapse Kitchen.
      expect(
        await chat.controller.updateChannel('recipes', '', areaId: kitchen!.id),
        isTrue,
      );
      expect(
        chat.controller.channelItems
            .firstWhere((c) => c.name == 'recipes')
            .areaId,
        '${kitchen.id}',
      );

      await chat.controller.toggleAreaCollapsed('${kitchen.id}');
      expect(
        chat.controller.areaItems
            .firstWhere((a) => a.id == '${kitchen.id}')
            .isCollapsed,
        isTrue,
      );

      // Deleting Kitchen leaves #recipes ungrouped and removes collapsed state.
      expect(await chat.controller.deleteArea(kitchen.id), isTrue);
      expect(chat.controller.areaItems.map((a) => a.name).toList(), [
        'Outdoors',
      ]);
      final recipes = chat.controller.channelItems.firstWhere(
        (c) => c.name == 'recipes',
      );
      expect(recipes.areaId, isNull);
      expect(chat.controller.isAreaCollapsed(kitchen.id), isFalse);

      // Move #recipes into Outdoors and back to ungrouped via clearArea.
      expect(
        await chat.controller.updateChannel('recipes', '', areaId: garden.id),
        isTrue,
      );
      expect(
        chat.controller.channelItems
            .firstWhere((c) => c.name == 'recipes')
            .areaId,
        '${garden.id}',
      );
      expect(
        await chat.controller.updateChannel('recipes', '', clearArea: true),
        isTrue,
      );
      expect(
        chat.controller.channelItems
            .firstWhere((c) => c.name == 'recipes')
            .areaId,
        isNull,
      );
    },
  );
}
