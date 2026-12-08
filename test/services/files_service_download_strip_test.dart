import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';

import '../support/fake_file_picker_platform.dart';

/// What a download asks the Quark to remove from a photo, and what the app
/// learns from the answer (#4496).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<Uri> requested;
  late Map<String, String> headers;
  late Directory saveDir;
  final settings = AppSettings.instance;

  setUp(() {
    requested = [];
    headers = {};
    saveDir = Directory.systemTemp.createTempSync('download_strip');
    FilePickerPlatform.instance = FakeFilePickerPlatform(saveDir);
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      requested.add(request.url);
      return http.Response('photo', 200, headers: headers);
    });
  });
  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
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

      final query = requested.single.queryParameters;
      expect(query['filePath'], 'Trip/a.jpg');
      expect(query['stripLocation'], 'true');
      expect(query['stripCamera'], 'false');
      expect(saved?.locationKept, isFalse);
    },
  );

  test('the toggles off ask for the stored bytes, explicitly', () async {
    settings.removeDownloadLocation.value = false;

    final saved = await FilesService.saveFile('Trip/a.jpg', fileName: 'a.jpg');

    final query = requested.single.queryParameters;
    expect(query['stripLocation'], 'false');
    expect(query['stripCamera'], 'false');
    expect(saved?.locationKept, isFalse);
  });

  test('a choice for one download wins and leaves the setting alone', () async {
    await FilesService.saveFile(
      'Trip/a.jpg',
      fileName: 'a.jpg',
      strip: const DownloadStrip(location: false, camera: true),
    );

    final query = requested.single.queryParameters;
    expect(query['stripLocation'], 'false');
    expect(query['stripCamera'], 'true');
    expect(settings.removeDownloadLocation.value, isTrue);
    expect(settings.removeDownloadCamera.value, isFalse);
  });

  test('a HEIC the Quark could not strip reports its location kept', () async {
    headers = {'x-quark-metadata-removed': 'false'};

    final saved = await FilesService.saveFile(
      'Trip/IMG_1.HEIC',
      fileName: 'IMG_1.HEIC',
    );

    expect(saved?.locationKept, isTrue);
  });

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

    final query = requested.single.queryParameters;
    expect(query['stripLocation'], 'true');
    expect(query['stripCamera'], 'true');
    await File(local).parent.delete(recursive: true);
  });
}
