import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show Brightness, Color, FontWeight;
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reader_style.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Tests reading style orchestration in `BookReaderController` (#4863):
/// applying built-ins, saving/renaming/deleting/updating styles, edited state,
/// and cross-device account sync while keeping active settings per-device.
void main() {
  const manifest = BookManifest(title: 'Dune', chapterSizes: [100]);

  BookReaderController makeController({
    required List<ReaderStyle> accountStore,
    ReaderSettings? localInitial,
    List<ReaderSettings?>? localSaved,
    int Function()? nextId,
    bool failSaves = false,
  }) {
    var counter = 0;
    return BookReaderController(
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
          (
            _, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => const ReadingState(),
      loadReaderSettings: () => localInitial,
      saveReaderSettings: (settings) async => localSaved?.add(settings),
      loadReaderStyles: () async => List<ReaderStyle>.from(accountStore),
      saveReaderStyles: (styles) async {
        if (failSaves) throw Exception('network down');
        accountStore
          ..clear()
          ..addAll(styles);
        return List<ReaderStyle>.from(accountStore);
      },
      generateStyleId: () => 'style-${nextId?.call() ?? ++counter}',
      listBooks: (_, _) async => const [],
      loadFont: (_, {regularOnly = false}) async {},
    );
  }

  test(
    'applying built-in styles updates local settings without saving to account',
    () async {
      final accountStore = <ReaderStyle>[];
      final localSaved = <ReaderSettings?>[];
      final controller = makeController(
        accountStore: accountStore,
        localSaved: localSaved,
      );
      addTearDown(controller.dispose);
      await controller.load();

      controller.appBrightness = Brightness.light;
      controller.applyStyle(ReaderStyle.largePrintId);
      expect(controller.selectedStyleId, ReaderStyle.largePrintId);
      expect(controller.isActiveStyleEdited, isFalse);
      expect(controller.readerSettings.font, BookFont.atkinsonHyperlegible);
      expect(controller.readerSettings.textSize, 30);
      expect(controller.readerSettings.weight, FontWeight.w500);
      expect(controller.readerSettings.lineHeight, 1.8);

      controller.applyStyle(ReaderStyle.highContrastId);
      expect(controller.readerSettings.pageColor, QuarkReaderPalette.customId);
      expect(controller.readerSettings.customPage, const Color(0xFFFFFFFF));
      expect(controller.readerSettings.customText, const Color(0xFF000000));
      expect(controller.readerSettings.weight, FontWeight.w700);

      controller.applyStyle(ReaderStyle.compactId);
      expect(controller.readerSettings.textSize, 16);
      expect(controller.readerSettings.lineHeight, 1.2);
      expect(controller.readerSettings.sideMargin, 16);
      expect(
        controller.readerSettings.paragraphStyle,
        BookParagraphStyle.indent,
      );

      controller.applyStyle(ReaderStyle.nightId);
      expect(controller.readerSettings.pageColor, QuarkReaderPalette.customId);
      expect(controller.readerSettings.customPage, const Color(0xFF000000));
      expect(controller.readerSettings.customText, ReaderStyle.nightTextColor);

      controller.applyStyle(ReaderStyle.standardId);
      expect(
        controller.builtInStyles.first.matches(controller.readerSettings),
        isTrue,
      );
      expect(controller.readerSettings.pageColor, isNull);
      expect(controller.readerSettings.textSize, 20);

      // Local device settings changed; account styles stayed untouched.
      expect(localSaved, hasLength(5));
      expect(accountStore, isEmpty);
    },
  );

  test('saving, editing, updating, renaming and deleting a saved style', () async {
    final accountStore = <ReaderStyle>[];
    final localSaved = <ReaderSettings?>[];
    final controller = makeController(
      accountStore: accountStore,
      localSaved: localSaved,
    );
    addTearDown(controller.dispose);
    await controller.load();

    // Tweak controls and save as "Evening".
    controller.setFont(BookFont.literata);
    controller.setPageColor('sepia');
    controller.setTextSizeStep(5); // 24
    await controller.saveCurrentAsStyle('Evening');

    expect(controller.savedStyles, hasLength(1));
    expect(controller.selectedStyleId, 'style-1');
    expect(controller.isActiveStyleEdited, isFalse);
    expect(controller.canUpdateActiveStyle, isFalse);
    expect(accountStore.single.name, 'Evening');
    expect(accountStore.single.font, BookFont.literata);

    // Duplicate name (case-insensitive) is refused.
    await expectLater(
      controller.saveCurrentAsStyle('evening'),
      throwsA(isA<MessageException>()),
    );

    // Changing a control marks the picked style as edited and offers Update style.
    controller.setTextSizeStep(6); // 27
    expect(controller.selectedStyleId, 'style-1');
    expect(controller.isActiveStyleEdited, isTrue);
    expect(controller.canUpdateActiveStyle, isTrue);

    // Update style writes the new values to the account and clears edited.
    await controller.updateActiveStyle();
    expect(controller.isActiveStyleEdited, isFalse);
    expect(controller.canUpdateActiveStyle, isFalse);
    expect(accountStore.single.textSize, 27);

    // Rename style updates the account.
    await controller.renameStyle('style-1', 'Bedtime');
    expect(accountStore.single.name, 'Bedtime');
    expect(controller.savedStyles.single.name, 'Bedtime');

    // Delete removes from account but leaves current device settings untouched.
    final beforeDelete = controller.readerSettings;
    await controller.deleteStyle('style-1');
    expect(controller.savedStyles, isEmpty);
    expect(accountStore, isEmpty);
    expect(controller.readerSettings, beforeDelete);
  });

  test(
    'editing after picking a built-in marks edited but does not allow Update style',
    () async {
      final controller = makeController(accountStore: []);
      addTearDown(controller.dispose);
      await controller.load();

      controller.applyStyle(ReaderStyle.largePrintId);
      expect(controller.isActiveStyleEdited, isFalse);

      controller.setFont(BookFont.geist);
      expect(controller.selectedStyleId, ReaderStyle.largePrintId);
      expect(controller.isActiveStyleEdited, isTrue);
      expect(controller.canUpdateActiveStyle, isFalse);
    },
  );

  test(
    'saved styles travel across devices while active settings stay per-device',
    () async {
      final sharedAccountStyles = <ReaderStyle>[];

      // Device A: pick Literata + Sepia and save as "Travel".
      final deviceA = makeController(
        accountStore: sharedAccountStyles,
        localInitial: const ReaderSettings(),
      );
      addTearDown(deviceA.dispose);
      await deviceA.load();
      deviceA.setFont(BookFont.literata);
      deviceA.setPageColor('sepia');
      deviceA.setTextSizeStep(5); // 24
      await deviceA.saveCurrentAsStyle('Travel');

      // Device B: starts with its own local settings (OpenDyslexic, size 18).
      const deviceBLocal = ReaderSettings(
        font: BookFont.openDyslexic,
        textSize: 18,
        pageColor: 'dark',
      );
      final deviceBSaved = <ReaderSettings?>[];
      final deviceB = makeController(
        accountStore: sharedAccountStyles,
        localInitial: deviceBLocal,
        localSaved: deviceBSaved,
      );
      addTearDown(deviceB.dispose);
      await deviceB.load();

      // Device B sees "Travel" from the account, while keeping its own active settings.
      expect(deviceB.savedStyles.map((s) => s.name), ['Travel']);
      expect(deviceB.readerSettings, deviceBLocal);
      expect(deviceBSaved, isEmpty);

      // Tapping "Travel" on Device B applies it to Device B locally.
      deviceB.applyStyle(deviceB.savedStyles.single.id);
      expect(deviceB.readerSettings.font, BookFont.literata);
      expect(deviceB.readerSettings.pageColor, 'sepia');
      expect(deviceB.readerSettings.textSize, 24);
      expect(deviceBSaved, hasLength(1));
    },
  );

  test('enforces 20-style limit', () async {
    final twenty = [
      for (var i = 0; i < ReaderStyle.maxSavedStyles; i++)
        ReaderStyle(id: 's-$i', name: 'Style $i'),
    ];
    final controller = makeController(accountStore: twenty);
    addTearDown(controller.dispose);
    await controller.load();

    expect(controller.canSaveMoreStyles, isFalse);
    await expectLater(
      controller.saveCurrentAsStyle('Twenty-one'),
      throwsA(isA<MessageException>()),
    );
  });
}
