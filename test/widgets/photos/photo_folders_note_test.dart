import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/photos/photo_folders_note.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// #4172: Photos says when some folders are left out, with a way to the
/// setting.
void main() {
  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('says folders are left out and links the setting '
        '(${size.width.toInt()})', (tester) async {
      setViewport(tester, size);
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PhotoFoldersNote(onOpenSettings: () => opened++),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(
        find.text('Some folders are not shown in Photos.'),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('photo_folders_note_settings')),
      );
      expect(opened, 1);
    });
  }
}
