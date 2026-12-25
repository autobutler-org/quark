import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/document_save_controller.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/document_save_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show ConnectionMode;

class _FakeTimer implements Timer {
  _FakeTimer(this.delay, this.callback);

  final Duration delay;
  final void Function() callback;

  @override
  bool isActive = true;

  @override
  int get tick => 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    isActive = false;
    callback();
  }
}

class _FakeSave {
  _FakeSave(this.text);

  final String text;
  final Completer<void> answer = Completer<void>();
}

/// #5389: a failed document save retries by itself and says where it stands.
void main() {
  final unreachable = http.ClientException('no route');

  late String text;
  late List<_FakeTimer> timers;
  late List<_FakeSave> saves;
  late ValueNotifier<bool> autoSave;
  late StreamController<void> reconnects;
  late ValueNotifier<ConnectionMode?> connection;
  late DocumentSaveController controller;

  setUp(() {
    text = '';
    timers = [];
    saves = [];
    autoSave = ValueNotifier(true);
    reconnects = StreamController<void>.broadcast(sync: true);
    connection = ValueNotifier(ConnectionMode.local);
    controller = DocumentSaveController(
      encode: () => utf8.encode(text),
      save: (bytes) {
        final save = _FakeSave(utf8.decode(bytes));
        saves.add(save);
        return save.answer.future;
      },
      autoSave: autoSave,
      reconnects: reconnects.stream,
      connectionChanges: connection,
      connectionMode: () => connection.value,
      createTimer: (delay, callback) {
        final timer = _FakeTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
      randomFraction: () => 1,
    );
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
    reconnects.close();
  });

  List<_FakeTimer> pending() => timers.where((t) => t.isActive).toList();

  void edit(String next) {
    text = next;
    controller.markEdited();
  }

  Future<void> land() async {
    saves.last.answer.complete();
    await pumpEventQueue();
  }

  Future<void> fail(Object error) async {
    saves.last.answer.completeError(error);
    await pumpEventQueue();
  }

  /// Ends the only timer running: the countdown or a retry.
  Future<void> elapse() async {
    pending().single.fire();
    await pumpEventQueue();
  }

  Future<void> editAndFail(Object error) async {
    edit('one');
    await elapse();
    await fail(error);
  }

  test('goes from saved to unsaved, saving and saved', () async {
    expect(controller.status, DocumentSaveStatus.saved);

    edit('one');
    expect(controller.status, DocumentSaveStatus.unsaved);
    expect(pending().single.delay, DocumentSaveConfig.autoSaveDelay);

    await elapse();
    expect(controller.status, DocumentSaveStatus.saving);
    expect(controller.hasUnsavedEdits, isTrue);

    await land();
    expect(controller.status, DocumentSaveStatus.saved);
    expect(controller.hasUnsavedEdits, isFalse);
    expect(utf8.decode(controller.lastSaved!.bytes), 'one');
    expect(controller.lastSaved!.revision, controller.revision);
  });

  test('listeners hear status changes, not every edit', () {
    var heard = 0;
    controller.addListener(() => heard++);
    edit('one');
    edit('two');
    edit('three');
    expect(heard, 1);
  });

  test('a transient failure waits and retries with a capped backoff', () async {
    await editAndFail(unreachable);
    final delays = <int>[];
    for (var i = 0; i < 8; i++) {
      expect(controller.status, DocumentSaveStatus.waiting);
      delays.add(pending().single.delay.inSeconds);
      await elapse();
      expect(controller.status, DocumentSaveStatus.waiting);
      await fail(unreachable);
    }
    expect(delays, [1, 2, 4, 8, 16, 32, 60, 60]);

    await elapse();
    await land();
    expect(controller.status, DocumentSaveStatus.saved);
    expect(controller.failure, isNull);
    expect(pending(), isEmpty);

    edit('two');
    await elapse();
    await fail(unreachable);
    expect(pending().single.delay, DocumentSaveConfig.retryInitial);
  });

  test('typing while waiting neither skips the backoff nor is lost', () async {
    await editAndFail(unreachable);
    edit('two');
    final countdown = pending().firstWhere(
      (t) => t.delay == DocumentSaveConfig.autoSaveDelay,
    );
    countdown.fire();
    await pumpEventQueue();
    expect(saves, hasLength(1));

    await elapse();
    expect(saves.last.text, 'two');
  });

  for (final (name, signal) in <(String, void Function())>[
    ('the events socket reopens', () => reconnects.add(null)),
    (
      'the Quark answers at an address again',
      () {
        connection.value = ConnectionMode.offline;
        expect(saves, hasLength(1));
        connection.value = ConnectionMode.remote;
      },
    ),
  ]) {
    test('retries at once when $name', () async {
      await editAndFail(unreachable);
      signal();
      await pumpEventQueue();
      expect(saves, hasLength(2));
      expect(pending(), isEmpty);
      await land();
      expect(controller.status, DocumentSaveStatus.saved);
    });
  }

  test('a reconnect with nothing waiting sends nothing', () async {
    edit('one');
    reconnects.add(null);
    await pumpEventQueue();
    expect(saves, isEmpty);
  });

  for (final error in <Object>[
    const ApiException(403),
    const ApiException(404),
    const ApiException(413),
    const ApiException(507),
    const DriveNotConnected(),
    const UnauthorizedException(),
  ]) {
    test('$error is not retried and stays until the user saves', () async {
      await editAndFail(error);
      expect(controller.status, DocumentSaveStatus.failed);
      expect(controller.failure!.error, error);
      expect(pending(), isEmpty);

      reconnects.add(null);
      edit('two');
      await elapse();
      expect(saves, hasLength(1));
      expect(controller.status, DocumentSaveStatus.failed);

      final saved = controller.saveNow();
      expect(controller.status, DocumentSaveStatus.saving);
      await land();
      expect(await saved, isNull);
      expect(saves.last.text, 'two');
      expect(controller.status, DocumentSaveStatus.saved);
    });
  }

  for (final error in <Object>[
    unreachable,
    TimeoutException('slow'),
    const ApiException(429),
    const ApiException(500),
    const ApiException(503),
  ]) {
    test('$error is retried', () async {
      await editAndFail(error);
      expect(controller.status, DocumentSaveStatus.waiting);
      expect(pending(), hasLength(1));
    });
  }

  test('an edit made during a save stays unsaved and is saved next', () async {
    edit('one');
    await elapse();
    edit('two');
    await elapse();
    expect(saves, hasLength(1), reason: 'one save at a time');

    saves.first.answer.complete();
    await pumpEventQueue();
    expect(utf8.decode(controller.lastSaved!.bytes), 'one');
    expect(controller.hasUnsavedEdits, isTrue);
    expect(saves.map((s) => s.text), ['one', 'two']);

    await land();
    expect(controller.status, DocumentSaveStatus.saved);
  });

  test('an edit whose countdown outlasts the save is still saved', () async {
    edit('one');
    await elapse();
    edit('two');
    await land();
    expect(controller.status, DocumentSaveStatus.unsaved);
    await elapse();
    expect(saves.last.text, 'two');
  });

  test('an edit made during a retry is saved after it lands', () async {
    await editAndFail(unreachable);
    await elapse();
    edit('two');
    await elapse();
    expect(saves, hasLength(2));
    await land();
    expect(saves.last.text, 'two');
  });

  test('asking during a save waits for it, then saves the rest', () async {
    autoSave.value = false;
    edit('one');
    unawaited(controller.saveNow());
    edit('two');
    final second = controller.saveNow();
    expect(saves, hasLength(1));
    await land();
    expect(saves.last.text, 'two');
    await land();
    expect(await second, isNull);
    expect(controller.hasUnsavedEdits, isFalse);
  });

  group('with auto-save off', () {
    setUp(() => autoSave.value = false);

    test('an edit is not saved', () {
      edit('one');
      expect(pending(), isEmpty);
      expect(controller.status, DocumentSaveStatus.unsaved);
    });

    test('a save the user asked for is retried as they asked it', () async {
      edit('one');
      final asked = controller.saveNow();
      await fail(unreachable);
      expect((await asked)!.kind, DocumentSaveFailureKind.transient);
      expect(controller.status, DocumentSaveStatus.waiting);

      edit('two');
      await elapse();
      expect(saves.last.text, 'one');
      await land();
      expect(controller.status, DocumentSaveStatus.unsaved);
      expect(saves, hasLength(2));
    });

    test('turning it off drops the retry of an auto-save', () async {
      autoSave.value = true;
      await editAndFail(unreachable);
      autoSave.value = false;
      expect(pending(), isEmpty);
      expect(controller.status, DocumentSaveStatus.unsaved);
    });

    test('turning it off mid-save does not retry a failure', () async {
      autoSave.value = true;
      edit('one');
      await elapse();
      autoSave.value = false;
      await fail(unreachable);
      expect(pending(), isEmpty);
      expect(controller.status, DocumentSaveStatus.unsaved);
    });
  });

  test('the leave prompt holds retries, and staying resumes them', () async {
    await editAndFail(unreachable);
    final answer = Completer<bool>();
    final leave = controller.confirmLeave(() => answer.future);
    await pumpEventQueue();
    expect(pending(), isEmpty);
    reconnects.add(null);
    await pumpEventQueue();
    expect(saves, hasLength(1));

    answer.complete(false);
    expect(await leave, isFalse);
    expect(controller.status, DocumentSaveStatus.waiting);
    pending()
        .firstWhere((t) => t.delay == DocumentSaveConfig.retryInitial)
        .fire();
    expect(saves, hasLength(2));
  });

  test('disposing stops retries and ignores a late answer', () async {
    await editAndFail(unreachable);
    await elapse();
    controller.dispose();
    await fail(unreachable);
    expect(pending(), isEmpty);
    expect(reconnects.hasListener, isFalse);
  });
}
