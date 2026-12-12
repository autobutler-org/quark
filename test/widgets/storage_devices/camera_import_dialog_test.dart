import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/camera_card_offer.dart';
import 'package:quark/widgets/storage_devices/camera_import_dialog.dart';

/// #4186: the dialog that asks where a camera card's photos go.
void main() {
  const offer = CameraCardOffer(
    deviceSerial: 'CARD01',
    photos: 214,
    videos: 6,
    bytes: 0,
    imported: false,
    activeJobId: 0,
    destinationSerial: 'USB2',
    destinationPath: 'Trips/Camera',
  );
  const drives = <CameraImportDrive>[
    (serial: '', name: 'Built-in storage'),
    (serial: 'USB2', name: 'Photos drive'),
  ];

  /// Opens the dialog and records what it pops in [popped], set to a
  /// sentinel until then.
  Future<List<CameraImportChoice?>> openDialog(
    WidgetTester tester, {
    Future<String?> Function(String serial, String name)? pickFolder,
  }) async {
    final popped = <CameraImportChoice?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              popped.add(
                await showDialog<CameraImportChoice>(
                  context: context,
                  builder: (_) => CameraImportDialog(
                    cardName: 'EOS_DIGITAL',
                    offer: offer,
                    drives: drives,
                    pickFolder: pickFolder ?? (_, _) async => null,
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return popped;
  }

  testWidgets('offers the last folder and says what the card holds', (
    tester,
  ) async {
    await openDialog(tester);

    expect(find.text('Import from EOS_DIGITAL'), findsOneWidget);
    expect(find.textContaining('214 photos and 6 videos'), findsOneWidget);
    expect(find.text('Photos drive'), findsOneWidget);
    expect(find.text('Trips/Camera'), findsOneWidget);
  });

  testWidgets('Import pops the drive, the chosen folder and eject', (
    tester,
  ) async {
    final asked = <String>[];
    final popped = await openDialog(
      tester,
      pickFolder: (serial, name) async {
        asked.add(serial);
        return '/Holiday/2026';
      },
    );

    await tester.tap(find.byKey(const ValueKey('camera_import_change_folder')));
    await tester.pumpAndSettle();
    expect(asked, ['USB2']);
    expect(find.text('Holiday/2026'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('camera_import_eject')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('camera_import_start')));
    await tester.pumpAndSettle();

    expect(popped, [(serial: 'USB2', path: 'Holiday/2026', eject: true)]);
  });

  testWidgets('Cancel pops nothing', (tester) async {
    final popped = await openDialog(tester);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(popped, [null]);
  });
}
