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
  _FakeSave(this.text, this.base);

  final String text;
  final String base;
  final Completer<void> answer = Completer<void>();
}

/// #5389: a failed document save retries by itself and says where it stands.
void main() {
  final unreachable = http.ClientException('no route');

  late String text;
  late List<_FakeTimer> timers;
  late List<_FakeSave> saves;
  late Future<Uint8List> Function() fetch;
  late ValueNotifier<bool> autoSave;
  late StreamController<void> reconnects;
  late ValueNotifier<ConnectionMode?> connection;
  late DocumentSaveController controller;

  setUp(() {
    text = '';
    timers = [];
    saves = [];
    fetch = () => throw StateError('nothing should be read back');
    autoSave = ValueNotifier(true);
    reconnects = StreamController<void>.broadcast(sync: true);
    connection = ValueNotifier(ConnectionMode.local);
    controller = DocumentSaveController(
      encode: () => utf8.encode(text),
      fetch: () => fetch(),
      save: (bytes, base) {
        final save = _FakeSave(utf8.decode(bytes), base);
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
    const DriveNotResponding(),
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

  group('a save that would replace another copy (#5391)', () {
    const refusal = ApiException(412);

    String hash(String text) => documentSha256(utf8.encode(text));

    void holds(String text) => fetch = () async => utf8.encode(text);

    setUp(() => controller.opened(utf8.encode('start')));

    test('every save names the copy its edits started from', () async {
      edit('one');
      await elapse();
      expect(saves.last.base, hash('start'));
      edit('two');
      await land();
      await elapse();
      expect(saves.last.text, 'two');
      expect(saves.last.base, hash('one'));
    });

    test('a new, empty document has a copy to name too', () async {
      controller.opened(const []);
      edit('one');
      await elapse();
      expect(saves.last.base, hash(''));
    });

    test('a newer copy stops auto-save until the user saves', () async {
      holds('theirs');
      await editAndFail(refusal);
      expect(controller.status, DocumentSaveStatus.changed);
      expect(controller.failure!.isConflict, isTrue);
      expect(controller.hasUnsavedEdits, isTrue);

      edit('two');
      if (pending().isNotEmpty) await elapse();
      reconnects.add(null);
      await pumpEventQueue();
      expect(saves, hasLength(1));
      expect(controller.status, DocumentSaveStatus.changed);

      final first = controller.failure;
      final again = controller.saveNow();
      await pumpEventQueue();
      expect(saves.last.base, hash('start'));
      await fail(refusal);
      expect(await again, isNot(same(first)));
      expect(controller.status, DocumentSaveStatus.changed);
    });

    test('a document that is gone says so', () async {
      fetch = () async => throw const ApiException(404);
      await editAndFail(refusal);
      expect(controller.status, DocumentSaveStatus.missing);
      expect(controller.failure!.isConflict, isTrue);
    });

    test('an unplugged drive is not a document that is gone', () async {
      fetch = () async => throw const DriveNotConnected();
      await editAndFail(refusal);
      expect(controller.status, DocumentSaveStatus.failed);
    });

    test('a copy that cannot be read back is asked for again', () async {
      fetch = () async => throw unreachable;
      await editAndFail(refusal);
      expect(controller.status, DocumentSaveStatus.waiting);
      holds('theirs');
      await elapse();
      await fail(refusal);
      expect(controller.status, DocumentSaveStatus.changed);
    });

    test('a save whose answer got lost is done when it had landed', () async {
      await editAndFail(unreachable);
      holds('one');
      await elapse();
      expect(saves.last.base, hash('start'));
      await fail(refusal);
      expect(controller.status, DocumentSaveStatus.saved);
      expect(controller.baseSha256, hash('one'));
      expect(saves, hasLength(2));
    });

    test('newer edits go over an earlier save whose answer got lost', () async {
      await editAndFail(unreachable);
      edit('two');
      await pumpEventQueue();
      for (final timer in pending()) {
        timer.fire();
      }
      await pumpEventQueue();
      expect(saves.last.text, 'two');
      holds('one');
      await fail(refusal);
      expect(saves.last.text, 'two');
      expect(saves.last.base, hash('one'));
      expect(controller.status, DocumentSaveStatus.waiting);
      await land();
      expect(controller.status, DocumentSaveStatus.saved);
      expect(saves, hasLength(3));
    });

    test('a copy changed again under that second try still asks', () async {
      await editAndFail(unreachable);
      text = 'two';
      controller.markEdited();
      unawaited(controller.saveNow());
      await pumpEventQueue();
      holds('one');
      await fail(refusal);
      holds('theirs');
      await fail(refusal);
      expect(controller.status, DocumentSaveStatus.changed);
    });

    test(
      'what was sent before the last save that landed does not count',
      () async {
        edit('one');
        await elapse();
        await land();
        edit('two');
        await elapse();
        await land();
        holds('one');
        edit('three');
        await elapse();
        await fail(refusal);
        expect(controller.status, DocumentSaveStatus.changed);
      },
    );

    test('edits restored without a base never pass as current', () async {
      controller.restoredEdits(null);
      await elapse();
      expect(saves.last.base, hash(''));
    });

    test('adopting the newer copy leaves nothing unsaved', () async {
      holds('theirs');
      await editAndFail(refusal);
      text = 'theirs';
      controller.adopt(utf8.encode('theirs'));
      expect(controller.status, DocumentSaveStatus.saved);
      expect(controller.hasUnsavedEdits, isFalse);
      edit('theirs and mine');
      await elapse();
      expect(saves.last.base, hash('theirs'));
    });

    test('saving elsewhere goes on from there, or changes nothing', () async {
      holds('theirs');
      await editAndFail(refusal);
      final error = await controller.saveElsewhere((_) async => throw refusal);
      expect(error, refusal);
      expect(controller.status, DocumentSaveStatus.changed);

      expect(await controller.saveElsewhere((_) async {}), isNull);
      expect(controller.status, DocumentSaveStatus.saved);
      expect(controller.baseSha256, hash('one'));
    });
  });
}
