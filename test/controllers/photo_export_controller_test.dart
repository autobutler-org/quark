import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_export_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_export.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const one = [(serial: '', relPath: 'Trip/IMG_1.jpg')];
  const two = [
    (serial: '', relPath: 'Trip/IMG_1.jpg'),
    (serial: '', relPath: 'Trip/IMG_2.jpg'),
  ];

  /// A controller whose exports are recorded, answering [outcome] or
  /// throwing [error].
  ({PhotoExportController controller, List<Map<String, Object?>> calls}) build(
    List<({String serial, String relPath})> photos, {
    PhotoExportOutcome outcome = (
      relPath: 'Trip/IMG_1 (export).jpg',
      jobId: null,
    ),
    Object? error,
    String? savedAt = '/tmp/IMG_1 (export).jpg',
  }) {
    final calls = <Map<String, Object?>>[];
    final controller = PhotoExportController(
      photos: photos,
      exportPhotos: (photos, settings, {folder, folderSerial = ''}) async {
        calls.add({
          'kind': 'export',
          'photos': photos.length,
          'settings': settings,
          'folder': folder,
        });
        if (error != null) throw error;
        return outcome;
      },
      savePhotoExport: (relPath, settings, {serial}) async {
        calls.add({'kind': 'download', 'relPath': relPath});
        if (error != null) throw error;
        return savedAt;
      },
      listFiles: (path, serial) async => const <FileNode>[],
    );
    return (controller: controller, calls: calls);
  }

  test('starts at the defaults: JPEG at 90, location removed, beside', () {
    final (:controller, calls: _) = build(one);
    expect(controller.settings, const PhotoExportSettings());
    expect(controller.settings.metadata, PhotoExportMetadata.removeLocation);
    expect(controller.allowDownload, isTrue);
    expect(PhotoExportController.unavailableFormats.keys, {
      PhotoExportFormat.webp,
      PhotoExportFormat.avif,
      PhotoExportFormat.heic,
    });
  });

  test(
    'exports one photo beside the original with the settings chosen',
    () async {
      final (:controller, :calls) = build(one);
      controller.update(
        const PhotoExportSettings(
          longEdge: 2048,
          format: PhotoExportFormat.png,
        ),
      );

      expect(await controller.export(), PhotoExportDone.written);
      expect(calls.single['folder'], isNull);
      expect((calls.single['settings']! as PhotoExportSettings).longEdge, 2048);
      expect(controller.isExporting, isFalse);
    },
  );

  test('exports into the folder picked', () async {
    final (:controller, :calls) = build(one);
    controller.selectFolder('/For Mom');

    expect(controller.folderName, 'For Mom');
    expect(controller.settings.destination, PhotoExportDestination.folder);
    await controller.export();
    expect(calls.single['folder'], '/For Mom');
  });

  test('several photos queue a job and cannot be downloaded', () async {
    final (:controller, :calls) = build(
      two,
      outcome: (relPath: null, jobId: 7),
    );
    expect(controller.allowDownload, isFalse);
    expect(await controller.export(), PhotoExportDone.queued);
    expect(calls.single['photos'], 2);
  });

  test('a download saves to this device; a canceled save is nothing', () async {
    var (:controller, :calls) = build(one);
    controller.update(
      const PhotoExportSettings(destination: PhotoExportDestination.download),
    );
    expect(await controller.export(), PhotoExportDone.downloaded);
    expect(calls.single['kind'], 'download');

    (:controller, :calls) = build(one, savedAt: null);
    controller.update(
      const PhotoExportSettings(destination: PhotoExportDestination.download),
    );
    expect(await controller.export(), isNull);
    expect(controller.error, isNull);
  });

  test('a refusal is a sentence from Errors', () async {
    final (:controller, calls: _) = build(
      one,
      error: const ApiException(415, 'export'),
    );
    expect(await controller.export(), isNull);
    expect(controller.error, Errors.cantReadPhotoToExport);
  });

  test('update and selectFolder after dispose are no-ops', () {
    final (:controller, calls: _) = build(one);
    controller.dispose();
    expect(
      () => controller.update(
        const PhotoExportSettings(format: PhotoExportFormat.png),
      ),
      returnsNormally,
    );
    expect(() => controller.selectFolder('/For Mom'), returnsNormally);
    expect(controller.folder, isNull);
    expect(controller.settings.format, PhotoExportFormat.jpeg);
  });
}
