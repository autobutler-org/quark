import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/shared_library_controller.dart';
import 'package:quark/models/group.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/shared_library_setting.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart';

/// #4181: an admin turns the shared library on and chooses who is in it.
void main() {
  const everyone = SharedLibrary(
    path: 'groups/everyone/Shared library',
    groupId: 1,
  );
  const family = SharedLibrary(path: 'groups/Kin/Shared library', groupId: 7);

  late SharedLibrary stored;
  late List<(bool, int?)> saves;
  Object? loadError;
  Object? saveError;
  var changes = 0;

  setUp(() {
    stored = const SharedLibrary.off();
    saves = [];
    loadError = null;
    saveError = null;
    changes = 0;
  });

  Future<void> pump(WidgetTester tester, {Size size = wideViewport}) async {
    setViewport(tester, size);
    final controller = SharedLibraryController(
      get: () async {
        if (loadError case final error?) throw error;
        return stored;
      },
      set: ({required enabled, groupId}) async {
        saves.add((enabled, groupId));
        if (saveError case final error?) throw error;
        return stored = !enabled
            ? const SharedLibrary.off()
            : groupId == 7
            ? family
            : everyone;
      },
      listGroups: () async => const [
        Group(id: 1, name: 'everyone', builtin: true),
        Group(id: 7, name: 'Kin'),
      ],
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedLibrarySetting(
              controller: controller,
              onChanged: () => changes++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final toggle = find.byKey(const ValueKey('settings_shared_library'));
  final who = find.byKey(const ValueKey('settings_shared_library_who'));

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('turns on for everyone, then for some '
        '(${size.width.toInt()} wide)', (tester) async {
      await pump(tester, size: size);
      expect(who, findsNothing);

      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(saves, [(true, null)]);
      expect(find.text('Everyone on this Quark'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(who);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kin').last);
      await tester.pumpAndSettle();

      expect(saves.last, (true, 7));
      expect(find.text('Kin'), findsOneWidget);
      expect(changes, 2);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(saves.last, (false, null));
      expect(who, findsNothing);
    });
  }

  testWidgets('a failed save puts the choice back and says so', (tester) async {
    stored = everyone;
    saveError = const ApiException(500, 'no');
    await pump(tester);

    await tester.tap(who);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kin').last);
    await tester.pumpAndSettle();

    expect(find.text('Everyone on this Quark'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings_shared_library_error')),
      findsOneWidget,
    );
  });

  testWidgets('a setting that could not be read cannot be changed', (
    tester,
  ) async {
    loadError = const ApiException(500, 'no');
    await pump(tester);

    expect(
      find.byKey(const ValueKey('settings_shared_library_error')),
      findsOneWidget,
    );
    expect(tester.widget<SettingsRow>(toggle).onChanged, isNull);
  });
}
