import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/send_copy_controller.dart';
import 'package:quark/services/file_clipboard.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/browser_sending.dart';
import 'package:share_plus/share_plus.dart';

/// Handing a file to another app (#4616, #5873).
void main() {
  const big = SendCopyController.prepareLimit + 1;
  late List<ShareParams> shared;
  late List<_Download> downloads;

  setUp(() {
    shared = [];
    downloads = [];
    downloadCopyToSend =
        (path, {serial, required fileName, abortTrigger, onProgress}) {
          final download = _Download('$serial:$path:$fileName', onProgress!);
          downloads.add(download);
          abortTrigger!.then((_) => download.fail(Exception('aborted')));
          return download.done.future;
        };
    shareThroughSystem = (params) async {
      shared.add(params);
      return const ShareResult('', ShareResultStatus.success);
    };
  });
  tearDown(() {
    downloadCopyToSend = FilesService.downloadForSending;
    shareThroughSystem = SharePlus.instance.share;
    saveCopyToSend = FilesService.saveFile;
    copyToSend = copyFileToClipboard;
    browserSending = null;
  });

  SendCopyController controller({Future<bool> Function()? confirm}) =>
      SendCopyController(
        path: 'Photos/a.heic',
        serial: 'usb1',
        name: 'a.heic',
        confirmKeepLocation: confirm,
      );
  const origin = Rect.fromLTWH(10, 20, 30, 40);

  test('hands the file to the share menu at the button', () async {
    final send = controller();
    final result = send.send(origin);
    await pumpEventQueue();
    downloads.single.finish();
    expect(await result, isNull);
    expect(downloads.single.asked, 'usb1:Photos/a.heic:a.heic');
    expect(shared.single.files!.single.path, '/tmp/x/a.heic');
    expect(shared.single.sharePositionOrigin, origin);
    expect(shared.single.text, isNull);
    expect(shared.single.uri, isNull);
    // Sent again without another fetch, anchored nowhere without bounds.
    expect(await send.send(Rect.zero), isNull);
    expect(shared.last.sharePositionOrigin, isNull);
    expect(downloads, hasLength(1));
    send.dispose();
    await pumpEventQueue();
    expect(downloads.single.deleted, isFalse, reason: 'the app reads it');
  });

  test('a small file is ready before it is asked for', () async {
    final send = controller();
    unawaited(send.prepare());
    downloads.single
      ..onProgress(0, 1000)
      ..finish();
    await pumpEventQueue();
    expect(send.isSending, isFalse);
    expect(await send.send(origin), isNull);
    expect(downloads, hasLength(1));
    expect(shared, hasLength(1));
  });

  test('sending takes over the fetch already running', () async {
    final send = controller();
    unawaited(send.prepare());
    downloads.single.onProgress(250, 1000);
    final result = send.send(origin);
    await pumpEventQueue();
    expect(send.progress, 0.25);
    downloads.single.finish();
    expect(await result, isNull);
    expect(downloads, hasLength(1));
  });

  test('a big file waits to be asked for, then shows its progress', () async {
    final send = controller();
    unawaited(send.prepare());
    downloads.single.onProgress(0, big);
    await pumpEventQueue();
    expect(downloads.single.done.isCompleted, isTrue);

    final result = send.send(origin);
    await pumpEventQueue();
    expect(downloads, hasLength(2));
    downloads.last.onProgress(big ~/ 2, big);
    expect(send.progress, closeTo(0.5, 0.01));
    expect(send.canCancel, isTrue);
    downloads.last.finish();
    expect(await result, isNull);
    expect(shared, hasLength(1));
  });

  test(
    'canceling sends nothing, says nothing, and can be tried again',
    () async {
      final send = controller();
      final result = send.send(origin);
      await pumpEventQueue();
      send.cancel();
      expect(send.isSending, isFalse);
      expect(await result, isNull);
      expect(shared, isEmpty);

      final again = send.send(origin);
      await pumpEventQueue();
      downloads.last.finish();
      expect(await again, isNull);
      expect(shared, hasLength(1));
    },
  );

  test('sending again right after canceling is not cut short', () async {
    final send = controller();
    final canceled = send.send(origin);
    await pumpEventQueue();
    send.cancel();
    final again = send.send(origin);
    expect(await canceled, isNull);
    await pumpEventQueue();
    expect(send.isSending, isTrue);
    downloads.last.finish();
    expect(await again, isNull);
    expect(shared, hasLength(1));
  });

  test('a copy nobody sent is deleted', () async {
    final send = controller();
    unawaited(send.prepare());
    downloads.single.finish();
    await pumpEventQueue();
    send.dispose();
    await pumpEventQueue();
    expect(downloads.single.deleted, isTrue);
  });

  test('closing the sheet stops the fetch', () async {
    final send = controller();
    final result = send.send(origin);
    await pumpEventQueue();
    send.dispose();
    expect(await result, isNull);
    expect(shared, isEmpty);
  });

  test('a kept location goes out only once confirmed', () async {
    var confirmed = false;
    final send = controller(confirm: () async => confirmed);
    final result = send.send(origin);
    await pumpEventQueue();
    downloads.single.finish(locationKept: true);
    expect(await result, isNull);
    expect(shared, isEmpty);
    confirmed = true;
    expect(await send.send(origin), isNull);
    expect(shared, hasLength(1));
  });

  test('a failed fetch comes back, but not one nobody asked for', () async {
    final failure = Exception('download');
    final send = controller();
    final prepared = send.prepare();
    downloads.single.fail(failure);
    await prepared;
    final result = send.send(origin);
    await pumpEventQueue();
    downloads.last.fail(failure);
    expect(await result, same(failure));
    expect(shared, isEmpty);
  });

  group('without a share menu', () {
    late List<String> saved;
    setUp(() {
      saved = [];
      saveCopyToSend = (path, {serial, fileName}) async {
        saved.add('$serial:$path:$fileName');
        return (savedAt: 'x', locationKept: false);
      };
    });

    SendCopyController saving() => SendCopyController(
      path: 'Photos/a.heic',
      serial: 'usb1',
      name: 'a.heic',
      route: SendRoute.save,
    );

    test('the file is saved, and nothing is fetched ahead', () async {
      final send = saving();
      await send.prepare();
      expect(await send.send(origin), isNull);
      expect(saved, ['usb1:Photos/a.heic:a.heic']);
      expect(send.outcome, SendOutcome.saved);
      expect(downloads, isEmpty);
      expect(shared, isEmpty);
    });

    test('on Linux the file is copied to paste, and kept for it', () async {
      final copied = <String>[];
      copyToSend = (path) async {
        copied.add(path);
        return true;
      };
      final send = SendCopyController(
        path: 'Photos/a.heic',
        serial: null,
        name: 'a.heic',
        route: SendRoute.clipboard,
      );
      unawaited(send.prepare());
      downloads.single.finish();
      expect(await send.send(origin), isNull);
      expect(copied, ['/tmp/x/a.heic']);
      expect(send.outcome, SendOutcome.copied);
      expect(shared, isEmpty);
      send.dispose();
      await pumpEventQueue();
      expect(downloads.single.deleted, isFalse, reason: 'not pasted yet');
    });

    test('a file that cannot be copied is saved', () async {
      copyToSend = (path) async => false;
      final send = SendCopyController(
        path: 'Photos/a.heic',
        serial: 'usb1',
        name: 'a.heic',
        route: SendRoute.clipboard,
      );
      final result = send.send(origin);
      await pumpEventQueue();
      downloads.single.finish();
      expect(await result, isNull);
      expect(saved, ['usb1:Photos/a.heic:a.heic']);
      expect(send.outcome, SendOutcome.saved);
    });

    test('a save that was called off claims nothing', () async {
      saveCopyToSend = (path, {serial, fileName}) async => null;
      final send = saving();
      expect(await send.send(origin), isNull);
      expect(send.outcome, isNull);
    });

    test('a browser is not asked to hold a very big file', () async {
      browserSending = _Browser();
      final send = controller();
      final result = send.send(origin);
      await pumpEventQueue();
      downloads.single.onProgress(0, SendCopyController.browserLimit + 1);
      expect(await result, isNull);
      expect(saved, ['usb1:Photos/a.heic:a.heic']);
      expect(send.outcome, SendOutcome.saved);
    });
  });

  group('in a browser', () {
    late _Browser browser;
    setUp(() => browserSending = browser = _Browser());

    Future<SendCopyController> sendOnce() async {
      final send = controller();
      final result = send.send(origin);
      await pumpEventQueue();
      downloads.single.finish();
      expect(await result, isNull);
      return send;
    }

    test('hands the file over under its name', () async {
      final send = await sendOnce();
      expect(shared.single.files!.single.name, 'a.heic');
      expect(shared.single.downloadFallbackEnabled, isFalse);
      expect(send.outcome, isNull);
    });

    test('asks for another tap once the first one ran out', () async {
      browser.tapIsFresh = false;
      final send = await sendOnce();
      expect(shared, isEmpty);
      expect(send.outcome, SendOutcome.ready);
      browser.tapIsFresh = true;
      expect(await send.send(origin), isNull);
      expect(shared, hasLength(1));
      expect(send.outcome, isNull);
      expect(downloads, hasLength(1));
    });

    test('saves a type the browser refuses', () async {
      shareThroughSystem = (_) async => throw Exception('NotAllowedError');
      final send = await sendOnce();
      expect(browser.saved, ['/tmp/x/a.heic as a.heic']);
      expect(send.outcome, SendOutcome.saved);
    });

    test('asks again when the tap ran out during the handover', () async {
      shareThroughSystem = (_) async {
        browser.tapIsFresh = false;
        throw Exception('NotAllowedError');
      };
      final send = await sendOnce();
      expect(browser.saved, isEmpty);
      expect(send.outcome, SendOutcome.ready);
    });
  });
}

class _Browser implements BrowserSending {
  @override
  bool canShareFiles = true;
  @override
  bool tapIsFresh = true;
  final List<String> saved = [];

  @override
  Future<void> save(String url, String name) async =>
      saved.add('$url as $name');
}

class _Download {
  _Download(this.asked, this.onProgress);

  final String asked;
  final void Function(int received, int? total) onProgress;
  final done = Completer<SendableCopy>();
  bool deleted = false;

  void finish({bool locationKept = false}) => done.complete(
    SendableCopy(
      path: '/tmp/x/a.heic',
      locationKept: locationKept,
      onDelete: () async => deleted = true,
    ),
  );

  void fail(Object error) {
    if (!done.isCompleted) done.completeError(error);
  }
}
