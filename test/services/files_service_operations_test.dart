import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/code_viewer_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_destination.dart';

import '../support/app_settings.dart';
import '../support/fake_file_picker_platform.dart';
import '../support/fake_quark_http.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  group('archive downloads', () {
    void answerTyped(String contentType, List<int> bytes) =>
        answerBytes(200, bytes, headers: {'content-type': contentType});

    test('asks for a JPEG of a TIFF entry and reports one', () async {
      answerTyped('image/jpeg', [0xff, 0xd8]);

      final entry = await FilesService.downloadArchiveFileBytes(
        'photos.zip',
        'pics/scan.TIFF',
        convertImages: true,
      );

      expect(requests.single.url.queryParameters['format'], 'jpeg');
      expect(entry.isJpeg, isTrue);
      expect(entry.bytes, Uint8List.fromList([0xff, 0xd8]));
    });

    // The Quark decodes no HEIC (#2382), so asking it for a JPEG is pointless.
    test('never asks for a JPEG of a HEIC entry', () async {
      answerTyped('application/octet-stream', [1]);

      await FilesService.downloadArchiveFileBytes(
        'photos.zip',
        'pics/IMG_1.HEIC',
        convertImages: true,
      );

      expect(
        requests.single.url.queryParameters.containsKey('format'),
        isFalse,
      );
    });

    // A viewer shows a HEIC through the preview a client rendered (#4470).
    test('loads a HEIC photo from its stored preview', () async {
      answerTyped('image/jpeg', [0xff, 0xd8]);

      final bytes = await FilesService.downloadFileBytes(
        'Camera/IMG_1.HEIC',
        serial: 'S1',
      );

      final url = requests.single.url;
      expect(url.path, '$apiBasePath/thumbnails/Camera/IMG_1.HEIC');
      expect(url.queryParameters['size'], 'preview');
      expect(url.queryParameters['serial'], 'S1');
      expect(bytes, Uint8List.fromList([0xff, 0xd8]));
    });

    // Without a preview, and with none this device can render (a test host
    // decodes no HEIC), the stored thumbnail stands in (#2382).
    test(
      'falls back to a HEIC\'s stored thumbnail without a preview',
      () async {
        answerWith((request) {
          if (request.url.queryParameters['size'] == 'lg') {
            return http.Response.bytes(
              [0xff, 0xd8],
              200,
              headers: {'content-type': 'image/jpeg'},
            );
          }
          return http.Response('{"error":"no preview"}', 404);
        });

        final bytes = await FilesService.downloadFileBytes('Camera/IMG_2.HEIC');

        expect(
          [for (final r in requests) r.url.queryParameters['size']],
          ['preview', 'preview', 'lg'],
        );
        expect(bytes, Uint8List.fromList([0xff, 0xd8]));
      },
    );

    // An older Quark ignores format=jpeg and sends the original bytes, which the
    // image viewer cannot draw, so the page must fall back to a download (#1851).
    test('reports original bytes from an older server as not JPEG', () async {
      answerTyped('application/octet-stream', [1, 2, 3]);

      final entry = await FilesService.downloadArchiveFileBytes(
        'photos.zip',
        'pics/scan.tiff',
        convertImages: true,
      );

      expect(requests.single.url.queryParameters['format'], 'jpeg');
      expect(entry.isJpeg, isFalse);
      expect(entry.bytes, Uint8List.fromList([1, 2, 3]));
    });

    test('never asks for a conversion unless told to', () async {
      answerTyped('application/octet-stream', [1]);

      await FilesService.downloadArchiveFileBytes('photos.zip', 'IMG_1.heic');
      await FilesService.downloadArchiveFileBytes(
        'photos.zip',
        'notes.txt',
        convertImages: true,
      );

      for (final request in requests) {
        expect(request.url.queryParameters.containsKey('format'), isFalse);
      }
    });
  });

  // #3191: a new folder names the device it goes to, and the device list an
  // upload starts from is not the cached one.
  group('create folder', () {
    setUp(() {
      StorageService.invalidateDeviceCache();
      answer(200, {'devices': <Object>[]});
    });

    tearDown(StorageService.invalidateDeviceCache);

    test('a new folder on a USB drive sends its serial', () async {
      await FilesService.createFolder('Docs', 'New', serial: 'USB 1');

      expect(requests.single.url.path, '$apiBasePath/files/folder/Docs');
      expect(requests.single.url.queryParameters, {'serial': 'USB 1'});
    });

    test('a new folder on built-in storage sends no serial', () async {
      await FilesService.createFolder('', 'New');

      expect(requests.single.url.path, '$apiBasePath/files/folder/');
      expect(requests.single.url.hasQuery, isFalse);
    });

    test('listDevicesFresh asks the Quark past the cache', () async {
      await StorageService.listDevices();
      await StorageService.listDevices();
      expect(requests, hasLength(1), reason: 'the second call is cached');

      await listDevicesFresh();
      expect(requests, hasLength(2));
    });
  });

  // What a download asks the Quark to remove from a photo, and what the app
  // learns from the answer (#4496).
  group('download strip', () {
    late Map<String, String> headers;
    late Directory saveDir;
    late FilePickerPlatform previousPicker;
    final settings = AppSettings.instance;

    setUp(() {
      headers = {};
      saveDir = Directory.systemTemp.createTempSync('download_strip');
      previousPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = FakeFilePickerPlatform(saveDir);
      answerWith((_) => http.Response('photo', 200, headers: headers));
    });

    tearDown(() {
      FilePickerPlatform.instance = previousPicker;
      saveDir.deleteSync(recursive: true);
      settings.removeDownloadLocation.value = DownloadStrip.defaults.location;
      settings.removeDownloadCamera.value = DownloadStrip.defaults.camera;
    });

    test(
      'Download sends the account choice, location removed by default',
      () async {
        headers = {'x-quark-metadata-removed': 'true'};

        final saved = await FilesService.saveFile(
          'Trip/a.jpg',
          fileName: 'a.jpg',
        );

        final query = requests.single.url.queryParameters;
        expect(query['filePath'], 'Trip/a.jpg');
        expect(query['stripLocation'], 'true');
        expect(query['stripCamera'], 'false');
        expect(saved?.locationKept, isFalse);
      },
    );

    test('the toggles off ask for the stored bytes, explicitly', () async {
      settings.removeDownloadLocation.value = false;

      final saved = await FilesService.saveFile(
        'Trip/a.jpg',
        fileName: 'a.jpg',
      );

      final query = requests.single.url.queryParameters;
      expect(query['stripLocation'], 'false');
      expect(query['stripCamera'], 'false');
      expect(saved?.locationKept, isFalse);
    });

    test(
      'a choice for one download wins and leaves the setting alone',
      () async {
        await FilesService.saveFile(
          'Trip/a.jpg',
          fileName: 'a.jpg',
          strip: const DownloadStrip(location: false, camera: true),
        );

        final query = requests.single.url.queryParameters;
        expect(query['stripLocation'], 'false');
        expect(query['stripCamera'], 'true');
        expect(settings.removeDownloadLocation.value, isTrue);
        expect(settings.removeDownloadCamera.value, isFalse);
      },
    );

    test(
      'a HEIC the Quark could not strip reports its location kept',
      () async {
        headers = {'x-quark-metadata-removed': 'false'};

        final saved = await FilesService.saveFile(
          'Trip/IMG_1.HEIC',
          fileName: 'IMG_1.HEIC',
        );

        expect(saved?.locationKept, isTrue);
      },
    );

    test('nothing is reported when removal was not asked for', () async {
      settings.removeDownloadLocation.value = false;
      headers = {'x-quark-metadata-removed': 'false'};

      final saved = await FilesService.saveFile(
        'Trip/IMG_1.HEIC',
        fileName: 'IMG_1.HEIC',
        strip: const DownloadStrip(location: false, camera: true),
      );

      expect(saved?.locationKept, isFalse);
    });

    test('Open with sends the account choice too', () async {
      settings.removeDownloadCamera.value = true;

      final local = await FilesService.downloadForOpenWith(
        'Trip/a.jpg',
        fileName: 'a.jpg',
      );

      final query = requests.single.url.queryParameters;
      expect(query['stripLocation'], 'true');
      expect(query['stripCamera'], 'true');
      await File(local).parent.delete(recursive: true);
    });
  });

  // #5277: the PDF engine fetches a download URL from a `blob:` worker, which
  // cannot resolve a relative one, so the URL is always a full address.
  group('download url', () {
    final page = Uri.parse(
      'http://127.0.0.1:8087/view/docs/report.pdf?a=b#top',
    );

    Future<void> useHost(String hostAddress) => useTestAppSettings(
      hosts: [HostEntry(name: 'Home', hostAddress: hostAddress)],
      secureStorage: <String, String>{},
    );

    test("the web build's host resolves against the page's origin", () async {
      await useHost('/');

      expect(
        FilesService.downloadUrl(
          'docs/my report.pdf',
          serial: 'a1',
          page: page,
        ),
        Uri.parse(
          'http://127.0.0.1:8087$apiBasePath/files/download'
          '?filePath=docs%2Fmy+report.pdf&serial=a1',
        ),
      );
    });

    test('a host with its own address ignores the page', () async {
      await useHost('https://quark.local');

      expect(
        FilesService.downloadUrl('docs/report.pdf', page: page),
        Uri.parse(
          'https://quark.local$apiBasePath/files/download?filePath=docs%2Freport.pdf',
        ),
      );
    });
  });

  // #3973: setting a file's modification time sends the file, its device and
  // the time in UTC, and tells a refusal from a Quark without the endpoint.
  group('modified time', () {
    late http.Response reply;

    setUp(() {
      reply = http.Response(
        '{"name":"IMG_1.jpg","modifiedAt":"2016-08-14T17:05:00Z"}',
        200,
      );
      answerWith((_) => reply);
    });

    Future<void> set() => FilesService.setModifiedTime(
      'Phone backup/IMG_1.jpg',
      serial: 'USB1',
      modifiedAt: DateTime.utc(2016, 8, 14, 17, 5),
    );

    test('sends the file, the device and the time', () async {
      await set();

      final request = requests.single;
      expect(request.method, 'PUT');
      expect(request.url.path, '$apiBasePath/files/modified-time');
      expect(jsonDecode(request.body), {
        'filePath': 'Phone backup/IMG_1.jpg',
        'serial': 'USB1',
        'modifiedAt': '2016-08-14T17:05:00.000Z',
      });
    });

    test('a refusal is an ApiException with its status', () async {
      reply = http.Response('{"error":"file not found"}', 404);

      await expectLater(
        set(),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
      );
    });

    test('a disconnected drive is a DriveNotConnected', () async {
      reply = http.Response('{"error":"storage device not found"}', 404);

      await expectLater(set(), throwsA(isA<DriveNotConnected>()));
    });

    test('a Quark answering with its web app is not a success', () async {
      reply = http.Response('<!doctype html><html></html>', 200);

      await expectLater(set(), throwsA(isNot(isA<ApiException>())));
    });
  });

  group('open with', () {
    setUp(() {
      answerWith(
        (request) => http.Response.bytes(
          request.url.queryParameters['filePath']!.codeUnits,
          200,
        ),
      );
    });

    // "Open with" hands the file to another app, which reads it after the call
    // returns: the file has to outlive the call, and carry its own name so the
    // system can pick an app by extension. The next open cleans up the last.
    test('lands the file under its name and keeps only the latest', () async {
      final first = await FilesService.downloadForOpenWith(
        'docs/report.pdf',
        fileName: 'report.pdf',
      );
      expect(first, endsWith('/report.pdf'));
      expect(await File(first).readAsString(), 'docs/report.pdf');

      final second = await FilesService.downloadForOpenWith(
        'docs/notes.txt',
        fileName: 'notes.txt',
      );
      expect(await File(second).readAsString(), 'docs/notes.txt');
      expect(
        File(first).existsSync(),
        isFalse,
        reason: 'the previous open-with file is deleted on the next open',
      );

      await File(second).parent.delete(recursive: true);
    });
  });

  // #5875: nothing but Quark opens what it stores.
  group('sending in a format', () {
    setUp(() => answer(200, {}));

    for (final (path, format, route) in [
      ('a/Trip.qdoc', CopyFormat.word, 'export/docx'),
      ('a/Trip.qdoc', CopyFormat.text, 'export/txt'),
      ('a/Trip.qdoc', CopyFormat.markdown, 'export/md'),
      ('a/Trip.qdoc', CopyFormat.html, 'export/html'),
      ('a/Budget.qsheet', CopyFormat.excel, 'export/xlsx'),
      ('a/Talk.qslide', CopyFormat.powerPoint, 'export/pptx'),
      ('a/Talk.qslide', CopyFormat.quark, 'download'),
    ]) {
      test('${format.name} comes from $route', () async {
        final copy = await FilesService.downloadForSending(
          path,
          serial: 'usb1',
          fileName: format.nameFor(path.split('/').last),
          format: format,
        );
        addTearDown(copy.delete);
        final url = requests.single.url;
        expect(url.path, '$apiBasePath/files/$route');
        expect(url.queryParameters['filePath'], path);
        expect(url.queryParameters['serial'], 'usb1');
        expect(copy.path, endsWith('/${format.nameFor(path.split('/').last)}'));
      });
    }

    test('a PDF is built here from the document', () async {
      answer(200, {
        'ops': [
          {'insert': 'Hello\n'},
        ],
      });
      final copy = await FilesService.downloadForSending(
        'a/Trip.qdoc',
        fileName: 'Trip.pdf',
        format: CopyFormat.pdf,
      );
      expect(copy.path, endsWith('/Trip.pdf'));
      final bytes = await File(copy.path).readAsBytes();
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
      await copy.delete();
      expect(File(copy.path).existsSync(), isFalse);
    });
  });

  // A delete or move the Quark refuses has to reach the user as a reason, not
  // a bare status (#2178).
  group('refusal', () {
    const homeRefusal = "a home folder can't be deleted or moved";

    final calls = <String, Future<void> Function()>{
      'deleteFile': () => FilesService.deleteFile('users', 'bob'),
      'deleteFiles': () => FilesService.deleteFiles(['bob'], rootDir: 'users'),
      'moveFile': () => FilesService.moveFile('users/bob', 'users/robert'),
    };

    for (final MapEntry(key: name, value: call) in calls.entries) {
      test("$name carries a 403's own sentence", () async {
        answer(403, {'error': homeRefusal});

        final error = await call().then<Object?>(
          (_) => null,
          onError: (e) => e,
        );

        expect(
          Errors.message(error, 'move the item'),
          "A home folder can't be deleted or moved.",
        );
      });

      test('$name keeps a 500 body out of the message', () async {
        answer(500, {
          'error': 'rename /srv/quark/users/bob: permission denied',
        });

        final error = await call().then<Object?>(
          (_) => null,
          onError: (e) => e,
        );

        expect(error, isA<ApiException>());
        expect(
          Errors.message(error, 'move the item'),
          'Your Quark ran into a problem. Try again.',
        );
      });
    }
  });

  group('selection zip', () {
    const paths = [
      (serial: '', filePath: 'Trip/a.jpg'),
      (serial: 'usb2', filePath: 'Camera/b.jpg'),
    ];
    const wire = [
      {'serial': '', 'filePath': 'Trip/a.jpg'},
      {'serial': 'usb2', 'filePath': 'Camera/b.jpg'},
    ];

    // Native platforms POST the selection as the `paths` form field and stream
    // the zip onto disk (#4195).
    test('posts the selection as a form and streams the zip to disk', () async {
      answerBytes(
        200,
        utf8.encode('zip bytes'),
        headers: {
          'content-disposition': 'attachment; filename="selection.zip"',
        },
      );

      final downloaded = await FilesService.downloadSelectionZip(paths);

      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '$apiBasePath/files/download-selection');
      expect(
        request.headers['content-type'],
        startsWith('application/x-www-form-urlencoded'),
      );
      expect(jsonDecode(request.bodyFields['paths']!), wire);
      expect(await File(downloaded.path).readAsString(), 'zip bytes');
      expect(downloaded.headers['content-disposition'], contains('selection'));
      await downloaded.delete();
    });

    test('a refused selection zip throws its status', () async {
      answer(503, {'error': 'busy'});

      await expectLater(
        FilesService.downloadSelectionZip(paths),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 503),
        ),
      );
    });

    // The web asks for a token bound to the selection, then submits a form.
    test('issues a token for exactly the selection', () async {
      answer(200, {
        'token': 'tok',
        'expiresAt': '2026-11-17T00:00:00Z',
        'selection': 'selection:abc',
      });

      final (:token, :selection) =
          await FilesService.createSelectionDownloadToken(paths);

      expect((token, selection), ('tok', 'selection:abc'));
      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '$apiBasePath/files/download-selection-token');
      expect(jsonDecode(request.body), {'paths': wire});
    });

    test('a token answer without a selection is an error', () async {
      answer(200, {'token': 'tok'});

      await expectLater(
        FilesService.createSelectionDownloadToken(paths),
        throwsException,
      );
    });
  });

  // A file on a drive that was unplugged after its link was made (#3981): every
  // read a viewer makes reports it as a [DriveNotConnected], which the viewer
  // says in plain words, rather than a bare 404.
  group('unplugged drive', () {
    final reads = <String, Future<Object?> Function()>{
      'createFolder': () =>
          FilesService.createFolder('Photos', '2026', serial: 'usb1'),
      'getFiles': () => FilesService.getFiles('Photos', serials: ['usb1']),
      'deleteFile': () =>
          FilesService.deleteFile('Photos', 'a.jpg', deviceSerial: 'usb1'),
      'deleteFiles': () => FilesService.deleteFiles(
        ['a.jpg'],
        rootDir: 'Photos',
        deviceSerial: 'usb1',
      ),
      'moveFile': () => FilesService.moveFile(
        'Photos/a.jpg',
        'Photos/b.jpg',
        oldDeviceSerial: 'usb1',
        newDeviceSerial: 'usb1',
      ),
      'uploadBytes': () =>
          FilesService.uploadBytes('Photos', 'a.jpg', [1, 2], serial: 'usb1'),
      'downloadFileBytes': () =>
          FilesService.downloadFileBytes('books/novel.pdf', serial: 'usb1'),
      'downloadOriginalBytes': () =>
          FilesService.downloadOriginalBytes('books/novel.pdf', serial: 'usb1'),
      'statFile': () =>
          FilesService.statFile('books/novel.pdf', serial: 'usb1'),
      'readRange': () => CodeViewerService.readRange(
        'books/notes.txt',
        start: 0,
        length: 16,
        serial: 'usb1',
      ),
    };

    for (final MapEntry(key: name, value: read) in reads.entries) {
      test('$name says the drive is not connected', () async {
        answer(404, {'error': 'storage device not found'});

        final error = await read().then<Object?>(
          (_) => null,
          onError: (e) => e,
        );

        expect(error, isA<DriveNotConnected>());
        expect(
          Errors.message(error, 'open the file'),
          Errors.driveNotConnected,
        );
      });
    }

    test('a file that is gone from an attached drive is still a 404', () async {
      answer(404, {'error': 'file not found'});

      final error = await FilesService.downloadFileBytes(
        'books/novel.pdf',
        serial: 'usb1',
      ).then<Object?>((_) => null, onError: (e) => e);

      expect(error, isNot(isA<DriveNotConnected>()));
      expect(
        Errors.message(error, 'open the file'),
        contains('no longer there'),
      );
    });
  });

  // #5953: a drive that stops answering while still mounted fails with 500
  // "storage device not responding", which maps to [DriveNotResponding] and
  // [Errors.driveNotResponding] rather than "Your Quark ran into a problem."
  group('drive not responding', () {
    final operations = <String, Future<Object?> Function()>{
      'createFolder': () =>
          FilesService.createFolder('Photos', '2026', serial: 'usb1'),
      'getFiles': () => FilesService.getFiles('Photos', serials: ['usb1']),
      'statFile': () =>
          FilesService.statFile('books/novel.pdf', serial: 'usb1'),
      'downloadFileBytes': () =>
          FilesService.downloadFileBytes('books/novel.pdf', serial: 'usb1'),
      'downloadOriginalBytes': () =>
          FilesService.downloadOriginalBytes('books/novel.pdf', serial: 'usb1'),
      'readRange': () => CodeViewerService.readRange(
        'books/notes.txt',
        start: 0,
        length: 16,
        serial: 'usb1',
      ),
      'uploadBytes': () =>
          FilesService.uploadBytes('Photos', 'a.jpg', [1, 2], serial: 'usb1'),
      'moveFile': () => FilesService.moveFile(
        'Photos/a.jpg',
        'Photos/b.jpg',
        oldDeviceSerial: 'usb1',
        newDeviceSerial: 'usb1',
      ),
      'deleteFile': () =>
          FilesService.deleteFile('Photos', 'a.jpg', deviceSerial: 'usb1'),
      'deleteFiles': () => FilesService.deleteFiles(
        ['a.jpg'],
        rootDir: 'Photos',
        deviceSerial: 'usb1',
      ),
    };

    for (final MapEntry(key: name, value: op) in operations.entries) {
      test('$name says the drive stopped responding', () async {
        answer(500, {
          'error': 'storage device not responding',
          if (name == 'uploadBytes') 'landed': <String>[],
        });

        final error = await op().then<Object?>((_) => null, onError: (e) => e);

        expect(error, isA<DriveNotResponding>());
        expect(
          Errors.message(error, 'create the folder'),
          Errors.driveNotResponding,
        );
      });
    }
  });
}
