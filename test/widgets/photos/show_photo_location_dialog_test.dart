import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_location_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/photos/show_photo_location_dialog.dart';

/// The location editor (#4175): a change closes it and reports done, a
/// refusal keeps it open with the reason, and Cancel changes nothing.
void main() {
  const photos = [
    (serial: '', relPath: 'a.jpg'),
    (serial: 'USB-1', relPath: 'b.jpg'),
  ];
  Finder key(String name) =>
      find.byKey(ValueKey('photo_location_dialog_$name'));

  /// Opens the dialog over a button and returns where its answer lands.
  Future<List<bool>> open(
    WidgetTester tester,
    ChangePhotoLocation changeLocation,
  ) async {
    final answers = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => answers.add(
                await showPhotoLocationDialog(
                  context,
                  photos: photos,
                  changeLocation: changeLocation,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return answers;
  }

  testWidgets('sets the typed position on every photo and closes', (
    tester,
  ) async {
    final sent = <String>[];
    final answers = await open(tester, (
      change, {
      required photos,
      latitude,
      longitude,
    }) async {
      sent.add('${change.apiValue} ${photos.length} $latitude,$longitude');
    });

    expect(find.text('Location of 2 photos'), findsOneWidget);
    await tester.enterText(key('field'), '55.95, -3.19');
    await tester.pump();
    await tester.tap(key('save'));
    await tester.pumpAndSettle();

    expect(sent, ['set 2 55.95,-3.19']);
    expect(answers, [true]);
    expect(key('field'), findsNothing);
  });

  testWidgets('a refusal stays in the open dialog', (tester) async {
    final answers = await open(tester, (
      change, {
      required photos,
      latitude,
      longitude,
    }) async {
      throw const ApiException(403, 'read only');
    });

    await tester.tap(key('remove'));
    await tester.pumpAndSettle();

    expect(key('field'), findsOneWidget);
    expect(
      find.text("You don't have permission to change the location."),
      findsOneWidget,
    );
    expect(answers, isEmpty);

    await tester.tap(key('cancel'));
    await tester.pumpAndSettle();
    expect(answers, [false]);
  });
}
