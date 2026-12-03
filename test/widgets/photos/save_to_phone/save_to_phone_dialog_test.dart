import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/save_to_phone_controller.dart';
import 'package:quark/models/save_to_phone.dart';
import 'package:quark/services/phone_gallery.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/photos/save_to_phone/save_to_phone_dialog.dart';

import '../../../support/tap_target_guidelines.dart' show setViewport;

/// The dialog a Save to phone run lives in (#4167): progress with Cancel
/// while it runs, then what was saved and why anything failed.
void main() {
  SaveToPhoneController controller({
    required List<String> paths,
    Future<void> Function(PhoneGallerySave save)? onSave,
    bool access = true,
  }) => SaveToPhoneController(
    items: () async => [
      for (final path in paths) SaveToPhoneItem(serial: '', path: path),
    ],
    requestAccess: () async => access,
    openIndex: () async => const EmptyPhoneGalleryIndex(),
    openLedger: () async => null,
    describe: (item) async => const SaveToPhoneDetails(),
    download: (serial, path, name) async =>
        PhoneGalleryFile(path: '/tmp/$name', delete: () async {}),
    save: (save) async {
      await onSave?.call(save);
      return 'id';
    },
    concurrency: 1,
  );

  Future<void> pump(WidgetTester tester, SaveToPhoneController c) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SaveToPhoneDialog(
            title: 'Restore to this phone',
            controller: c,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('shows progress, then the summary and each failure '
        '(${size.width.toInt()})', (tester) async {
      setViewport(tester, size);
      final gate = Completer<void>();
      final c = controller(
        paths: ['a.jpg', 'b.jpg', 'raw.cr3'],
        onSave: (_) => gate.future,
      );
      await pump(tester, c);

      expect(find.byKey(const ValueKey('save_to_phone_progress')), findsOne);
      expect(find.byKey(const ValueKey('save_to_phone_cancel')), findsOne);

      gate.complete();
      await tester.pumpAndSettle();

      expect(find.text('Saved 2 photos to this phone.'), findsOne);
      expect(find.text('1 photo couldn\'t be saved:'), findsOne);
      expect(find.text('raw.cr3'), findsOne);
      expect(find.text(Errors.photoLibraryRefusesKind), findsOne);
      expect(find.byKey(const ValueKey('save_to_phone_close')), findsOne);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Cancel stops after the photo being saved', (tester) async {
    final gate = Completer<void>();
    final c = controller(
      paths: ['a.jpg', 'b.jpg', 'c.jpg'],
      onSave: (_) => gate.future,
    );
    await pump(tester, c);

    await tester.tap(find.byKey(const ValueKey('save_to_phone_cancel')));
    await tester.pump();
    expect(find.text('Stopping after the photos being saved…'), findsOne);

    gate.complete();
    await tester.pumpAndSettle();
    expect(
      find.text('Canceled. Saved 1 photo to this phone before stopping.'),
      findsOne,
    );
  });

  testWidgets('says why when the phone refuses access', (tester) async {
    await pump(tester, controller(paths: ['a.jpg'], access: false));
    await tester.pumpAndSettle();

    expect(find.text(Errors.photoLibraryAddDenied), findsOne);
  });
}
