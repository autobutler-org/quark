import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_jpeg_download.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_viewer_actions.dart';

Future<void> _pumpAndDownload(
  WidgetTester tester,
  Future<SavedDownload?> Function(
    String path, {
    String? serial,
    String? fileName,
    DownloadStrip? strip,
  })
  save,
) async {
  saveViewedFile = save;
  addTearDown(() => saveViewedFile = FilesService.saveFile);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => downloadViewedFile(
              context,
              path: 'a/b.txt',
              serial: null,
              name: 'b.txt',
            ),
            child: const Text('go'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await tester.pump();
  await tester.pump();
}

/// The Download action's snack bar: a canceled save says nothing (#3160).
void main() {
  testWidgets('a canceled save shows no message', (tester) async {
    await _pumpAndDownload(
      tester,
      (path, {serial, fileName, strip}) async => null,
    );
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a completed save reports the download', (tester) async {
    await _pumpAndDownload(
      tester,
      (path, {serial, fileName, strip}) async =>
          (savedAt: '/home/me/b.txt', locationKept: false),
    );
    expect(find.text('Downloaded b.txt'), findsOneWidget);
  });

  // #4496: a type the Quark cannot strip went out with its location.
  testWidgets('a kept location says so', (tester) async {
    await _pumpAndDownload(
      tester,
      (path, {serial, fileName, strip}) async =>
          (savedAt: '/home/me/b.txt', locationKept: true),
    );
    expect(find.text(Errors.locationNotRemoved('b.txt')), findsOneWidget);
    expect(
      Errors.locationNotRemoved('b.txt'),
      contains('Location could not be removed from this file type'),
    );
  });

  group('the other location choice (#4496)', () {
    const on = DownloadStrip.defaults;
    final off = on.withLocation(false);

    test('flips the location for one download and names it', () {
      final withLocation = flippedLocationDownload('a.jpg', strip: on)!;
      expect(withLocation.label, 'Download with location');
      expect(withLocation.strip, off);

      final without = flippedLocationDownload('a.png', strip: off)!;
      expect(without.label, 'Download without location');
      expect(without.strip, on);
    });

    test('is not offered where Download could not remove it anyway', () {
      expect(flippedLocationDownload('clip.mov', strip: on), isNull);
      expect(flippedLocationDownload('notes.txt', strip: on), isNull);
    });

    testWidgets('reaches the save, and leaves the setting alone', (
      tester,
    ) async {
      final asked = <DownloadStrip?>[];
      saveViewedFile = (path, {serial, fileName, strip}) async {
        asked.add(strip);
        return (savedAt: '/home/me/a.jpg', locationKept: false);
      };
      addTearDown(() => saveViewedFile = FilesService.saveFile);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => downloadViewedPhoto(
                  context,
                  path: 'a.jpg',
                  serial: null,
                  name: 'a.jpg',
                  strip: off,
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump();

      expect(asked, [off]);
      expect(AppSettings.instance.removeDownloadLocation.value, isTrue);
      expect(find.text('Downloaded a.jpg'), findsOneWidget);
    });
  });

  testWidgets('a failed save reports an error, not the download', (
    tester,
  ) async {
    await _pumpAndDownload(
      tester,
      (path, {serial, fileName, strip}) async => throw Exception('boom'),
    );
    expect(find.textContaining('Downloaded'), findsNothing);
    expect(find.textContaining('boom'), findsNothing);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  group('Download as JPEG (#4188)', () {
    Future<void> pumpAndConvert(
      WidgetTester tester,
      Future<PhotoJpegDownload> Function() save,
    ) async {
      savePhotoAsJpeg =
          ({required path, required serial, required name, strip}) => save();
      addTearDown(() => savePhotoAsJpeg = downloadPhotoAsJpeg);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => downloadViewedPhotoAsJpeg(
                  context,
                  path: 'IMG_0001.HEIC',
                  serial: null,
                  name: 'IMG_0001.HEIC',
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('reports the JPEG it saved', (tester) async {
      await pumpAndConvert(
        tester,
        () async => (
          savedAt: '/d/IMG_0001.jpg',
          fileName: 'IMG_0001.jpg',
          converted: true,
        ),
      );
      expect(find.text('Downloaded IMG_0001.jpg'), findsOneWidget);
    });

    testWidgets('says why when the original was saved instead', (tester) async {
      await pumpAndConvert(
        tester,
        () async => (
          savedAt: '/d/IMG_0001.HEIC',
          fileName: 'IMG_0001.HEIC',
          converted: false,
        ),
      );
      expect(
        // A HEIC keeps its location; the account removes it by default.
        find.text(
          Errors.jpegConversionUnavailable('IMG_0001.HEIC', locationKept: true),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a canceled save shows no message', (tester) async {
      await pumpAndConvert(
        tester,
        () async => (savedAt: null, fileName: 'IMG_0001.jpg', converted: true),
      );
      expect(find.byType(SnackBar), findsNothing);
    });
  });
}
