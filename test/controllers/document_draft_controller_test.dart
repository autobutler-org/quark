import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/document_draft_controller.dart';
import 'package:quark/controllers/document_save_controller.dart';
import 'package:quark/models/document_draft.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/document_draft_store_memory.dart';
import 'package:quark_widgets/quark_widgets.dart' show ConnectionMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// #5390: unsaved edits are kept on the device until they are saved or given
/// up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  const host = 'http://localhost:8080';
  const account = 'ada';
  final clock = DateTime(2026, 5, 4, 9, 30);

  late MemoryDocumentDraftStore store;
  late DocumentDraftStore original;
  late ValueNotifier<bool> autoSave;
  late String text;
  late List<Completer<void>> saves;
  late List<void Function()> timers;
  late DocumentSaveController saving;
  late DocumentDraftController drafts;

  Uint8List bytes(String text) => utf8.encode(text);

  void open({String path = '/notes/a.qdoc'}) {
    saving = DocumentSaveController(
      encode: () => bytes(text),
      save: (_, _) {
        saves.add(Completer<void>());
        return saves.last.future;
      },
      fetch: () async => bytes('start'),
      autoSave: autoSave,
      reconnects: const Stream.empty(),
      connectionChanges: ValueNotifier(0),
      connectionMode: () => ConnectionMode.local,
      createTimer: (delay, run) => Timer(const Duration(days: 1), () {}),
    )..opened(bytes('start'));
    drafts = DocumentDraftController(
      path: path,
      serial: '',
      saves: saving,
      now: () => clock,
      createTimer: (delay, run) {
        timers.add(run);
        return Timer(const Duration(days: 1), () {});
      },
    );
  }

  void close() {
    drafts.dispose();
    saving.dispose();
  }

  void edit(String next) {
    text = next;
    saving.markEdited();
    drafts.edited();
  }

  Future<DocumentDraft?> stored([String path = 'notes/a.qdoc']) =>
      store.read(host, account, path: path);

  Future<String?> storedText([String path = 'notes/a.qdoc']) async {
    final draft = await stored(path);
    return draft == null ? null : utf8.decode(draft.bytes);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    original = documentDraftStore;
    documentDraftStore = store = MemoryDocumentDraftStore(now: () => clock);
    await AppSettings.instance.load();
    await AppSettings.instance.addHost(
      HostEntry(name: 'Test', hostAddress: host),
    );
    await AppSettings.instance.setUsername(account);
    autoSave = ValueNotifier(true);
    text = 'start';
    saves = [];
    timers = [];
    open();
  });

  tearDown(() async {
    if (!saving.isDisposed) close();
    documentDraftStore = original;
    await AppSettings.instance.setUsername(null);
  });

  test(
    'an edit is kept shortly after, with the copy it started from',
    () async {
      edit('one');
      edit('two');
      expect(timers, hasLength(1));
      expect(await stored(), isNull);

      timers.single();
      final draft = await stored();
      expect(utf8.decode(draft!.bytes), 'two');
      expect(draft.baseSha256, documentSha256(bytes('start')));
      expect(draft.writtenAt, clock);
    },
  );

  test('going to the background and closing keep edits at once', () async {
    edit('one');
    drafts.flush();
    expect(await storedText(), 'one');

    edit('two');
    close();
    expect(await storedText(), 'two');
  });

  test('a document without edits keeps nothing', () async {
    drafts.flush();
    close();
    expect(await stored(), isNull);
  });

  test('with auto-save off the draft is kept and nothing is saved', () async {
    autoSave.value = false;
    edit('one');
    timers.single();
    expect(await storedText(), 'one');
    expect(saves, isEmpty);
  });

  test('a save that lands removes the draft', () async {
    edit('one');
    drafts.flush();
    unawaited(saving.saveNow());
    await pumpEventQueue();
    expect(await storedText(), 'one');

    saves.single.complete();
    await pumpEventQueue();
    expect(await stored(), isNull);
    close();
    expect(await stored(), isNull);
  });

  test('a save that fails leaves the draft', () async {
    edit('one');
    drafts.flush();
    unawaited(saving.saveNow());
    await pumpEventQueue();
    saves.single.completeError(http.ClientException('no route'));
    await pumpEventQueue();
    expect(await storedText(), 'one');
  });

  test('an edit newer than the save that landed is kept on its base', () async {
    autoSave.value = false;
    edit('one');
    drafts.flush();
    unawaited(saving.saveNow());
    await pumpEventQueue();
    edit('two');
    saves.single.complete();
    await pumpEventQueue();

    final draft = await stored();
    expect(utf8.decode(draft!.bytes), 'two');
    expect(draft.baseSha256, documentSha256(bytes('one')));
  });

  test('edits given up are removed and not written again on close', () async {
    edit('one');
    drafts.flush();
    drafts.discard();
    close();
    expect(await stored(), isNull);
  });

  test('a draft survives a restart and comes back as unsaved edits', () async {
    edit('one');
    close();

    text = 'start';
    open();
    final draft = await drafts.pending(bytes('start'));
    expect(utf8.decode(draft!.bytes), 'one');

    text = 'one';
    drafts.restored(draft);
    expect(saving.hasUnsavedEdits, isTrue);
    expect(saving.baseSha256, documentSha256(bytes('start')));
    unawaited(saving.saveNow());
    await pumpEventQueue();
    saves.single.complete();
    await pumpEventQueue();
    expect(await stored(), isNull);
  });

  test('a restored draft keeps the base it had over a newer file', () async {
    edit('one');
    close();

    text = 'newer';
    open();
    saving.opened(bytes('newer'));
    final draft = await drafts.pending(bytes('newer'));
    text = 'one';
    drafts.restored(draft!);
    expect(saving.baseSha256, documentSha256(bytes('start')));
  });

  test('a draft equal to the document is removed without asking', () async {
    edit('one');
    close();

    text = 'one, as the editor writes it';
    open();
    expect(await drafts.pending(bytes('one')), isNull);
    expect(await stored(), isNull);

    edit('two');
    drafts.flush();
    expect(await drafts.pending(bytes('{ "two" }')), isNull);
    expect(await stored(), isNull);
  });

  test('the draft stays with the Quark and account that opened it', () async {
    edit('one');
    await AppSettings.instance.setUsername('bob');
    drafts.flush();
    expect(await storedText(), 'one');
    expect(await store.read(host, 'bob', path: 'notes/a.qdoc'), isNull);
  });

  test('a sign-out leaves nothing behind when the editor closes', () async {
    edit('one');
    drafts.flush();
    await store.forgetAccount(host, account);
    edit('two');
    close();
    expect(await stored(), isNull);
  });

  group('followMove', () {
    test('moves an open document and its unsaved edits', () async {
      edit('one');
      drafts.flush();
      edit('two');
      await DocumentDraftController.followMove(
        '/notes/a.qdoc',
        '/notes/b.qdoc',
      );
      expect(drafts.path, 'notes/b.qdoc');
      expect(await stored(), isNull);
      expect(await storedText('notes/b.qdoc'), 'two');
    });

    test('moves an open document inside a moved folder', () async {
      edit('one');
      await DocumentDraftController.followMove('/notes', '/old/notes');
      close();
      expect(await stored(), isNull);
      expect(await storedText('old/notes/a.qdoc'), 'one');
    });

    test('carries the draft of a document that is not open', () async {
      edit('one');
      close();
      await DocumentDraftController.followMove(
        '/notes/a.qdoc',
        '/b.qdoc',
        toSerial: 'usb',
      );
      expect(await stored(), isNull);
      final draft = await store.read(
        host,
        account,
        path: 'b.qdoc',
        serial: 'usb',
      );
      expect(utf8.decode(draft!.bytes), 'one');
      expect(draft.baseSha256, documentSha256(bytes('start')));
      expect(draft.writtenAt, clock);
    });

    test(
      'runs for every move the app makes, and not for a refused one',
      () async {
        var status = 403;
        sharedHttpClientFactory = () =>
            MockClient((_) async => http.Response('{}', status));
        resetSharedHttpClient();
        addTearDown(() {
          sharedHttpClientFactory = buildLocalTrustHttpClient;
          resetSharedHttpClient();
        });
        edit('one');
        close();
        await expectLater(
          FilesService.moveFile('/notes/a.qdoc', '/b.qdoc'),
          throwsA(anything),
        );
        await pumpEventQueue();
        expect(await storedText(), 'one');

        status = 200;
        await FilesService.moveFile('/notes/a.qdoc', '/b.qdoc');
        await pumpEventQueue();
        expect(await stored(), isNull);
        expect(await storedText('b.qdoc'), 'one');
      },
    );

    test('leaves other documents alone', () async {
      edit('one');
      await DocumentDraftController.followMove('/notes/a', '/notes/b');
      await DocumentDraftController.followMove(
        '/notes/a.qdoc',
        '/x.qdoc',
        fromSerial: 'usb',
      );
      expect(drafts.path, 'notes/a.qdoc');
    });
  });
}
