import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Brightness;
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reader_style.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/reader_config.dart';

/// Tests reader warmth orchestration in `BookReaderController` with injectable
/// persistence functions (#4861): stepping, clamping, persistence, style
/// isolation, and reset to defaults.
void main() {
  const manifest = BookManifest(title: 'Dune', chapterSizes: [100]);

  BookReaderController makeController({
    ReaderSettings? initial,
    List<ReaderSettings?>? saved,
  }) => BookReaderController(
    path: 'books/dune.epub',
    onReachable: const Stream<void>.empty(),
    loadDeviceName: () async => 'Pixel 8',
    loadDeviceId: () async => 'dev-1',
    loadLocalPlace: (_, {serial}) async => null,
    saveLocalPlace: (_, _, {serial}) async {},
    deleteLocalPlace: (_, {serial}) async {},
    loadManifest: (_, {serial}) async => manifest,
    loadChapter: (_, _, {serial}) async => const [],
    loadReadingState: (_, {serial}) async => const ReadingState(),
    saveReadingState:
        (_, {serial, required locator, required progress, deviceName}) async =>
            const ReadingState(),
    loadReaderSettings: () => initial,
    saveReaderSettings: (settings) async => saved?.add(settings),
    loadReaderStyles: () async => const [],
    saveReaderStyles: (styles) async => styles,
    listBooks: (_, _) async => const [],
    loadFont: (_, {regularOnly = false}) async {},
  );

  test(
    'setWarmthStep updates warmth, clamps bounds, and persists locally',
    () async {
      final saved = <ReaderSettings?>[];
      final controller = makeController(saved: saved);
      addTearDown(controller.dispose);
      await controller.load();

      expect(controller.readerSettings.warmth, 0.0);
      expect(controller.readerSettings.warmthStep, 0);

      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.setWarmthStep(4);
      expect(controller.readerSettings.warmth, 0.4);
      expect(controller.readerSettings.warmthStep, 4);
      expect(saved.last?.warmth, 0.4);
      expect(notifications, 1);

      // Repeating the same step is a no-op.
      controller.setWarmthStep(4);
      expect(notifications, 1);

      // Out-of-range steps clamp cleanly to table bounds.
      controller.setWarmthStep(99);
      expect(controller.readerSettings.warmth, ReaderConfig.warmthSteps.last);
      expect(
        controller.readerSettings.warmthStep,
        ReaderConfig.warmthSteps.length - 1,
      );

      controller.setWarmthStep(-5);
      expect(controller.readerSettings.warmth, ReaderConfig.warmthSteps.first);
      expect(controller.readerSettings.warmthStep, 0);
    },
  );

  test('loads persisted warmth across books on the same device', () async {
    final controller = makeController(
      initial: const ReaderSettings(warmth: 0.7, pageColor: 'sepia'),
    );
    addTearDown(controller.dispose);
    await controller.load();

    expect(controller.readerSettings.warmth, 0.7);
    expect(controller.readerSettings.warmthStep, 7);
    expect(controller.readerSettings.pageColor, 'sepia');
  });

  test('applying a reading style leaves warmth untouched', () async {
    final controller = makeController(
      initial: const ReaderSettings(warmth: 0.6),
    );
    addTearDown(controller.dispose);
    await controller.load();

    controller.appBrightness = Brightness.dark;
    controller.applyStyle(ReaderStyle.highContrastId);
    expect(controller.readerSettings.warmth, 0.6);

    controller.applyStyle(ReaderStyle.nightId);
    expect(controller.readerSettings.warmth, 0.6);
  });

  test(
    'resetReaderSettings resets warmth back to 0.0 and clears storage',
    () async {
      final saved = <ReaderSettings?>[];
      final controller = makeController(
        initial: const ReaderSettings(warmth: 0.8),
        saved: saved,
      );
      addTearDown(controller.dispose);
      await controller.load();

      expect(controller.readerSettings.warmth, 0.8);
      controller.resetReaderSettings();

      expect(controller.readerSettings.warmth, 0.0);
      expect(controller.readerSettings.warmthStep, 0);
      expect(saved.last, isNull);
    },
  );
}
