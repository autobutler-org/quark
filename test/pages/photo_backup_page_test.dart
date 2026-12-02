import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_backup_controller.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/pages/photo_backup_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #3569: the photo backup page says, for each device, whether its photos
/// are safely on the Quark, and asks before removing one.
void main() {
  final now = DateTime.utc(2026, 12, 2, 12);

  Future<List<String>> pumpPage(
    WidgetTester tester, {
    List<PhotoBackupDevice> devices = const [],
    Object? listError,
    Size size = const Size(390, 844),
  }) async {
    final held = [...devices];
    final forgotten = <String>[];
    final controller = PhotoBackupController(
      deviceId: () async => 'this-browser',
      platform: () => 'web',
      now: () => now,
      readLibrary: ({prompt = false}) async => null,
      reportLibrary: (id, platform, library) async {},
      listDevices: () async {
        if (listError != null) throw listError;
        return [...held];
      },
      forgetDevice: (id) async {
        forgotten.add(id);
        held.removeWhere((d) => d.id == id);
      },
    );
    addTearDown(controller.dispose);
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: PhotoBackupPage(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    return forgotten;
  }

  String statusOf(WidgetTester tester, String id) => tester
      .widget<Text>(find.byKey(ValueKey('backup_device_status_$id')))
      .data!;

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('warns about a phone with newer photos and admits what it '
        'cannot check (${size.width.toInt()} wide)', (tester) async {
      await pumpPage(
        tester,
        size: size,
        devices: [
          PhotoBackupDevice(
            id: 'phone',
            platform: 'ios',
            photoCount: 812,
            lastUploadAt: now.subtract(const Duration(days: 3)),
            library: DeviceLibrary(
              count: 900,
              newestAt: now.subtract(const Duration(days: 1)),
              checkedAt: now,
            ),
          ),
          PhotoBackupDevice(
            id: 'browser',
            platform: 'web',
            photoCount: 4,
            lastUploadAt: now.subtract(const Duration(days: 1)),
          ),
        ],
      );
      expect(statusOf(tester, 'phone'), contains('not yet on the Quark'));
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('backup_device_status_browser')),
        200,
      );
      expect(statusOf(tester, 'browser'), startsWith("Can't check"));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a device that has not copied for a long time is warned about', (
    tester,
  ) async {
    await pumpPage(
      tester,
      devices: [
        PhotoBackupDevice(
          id: 'tablet',
          platform: 'android',
          photoCount: 96,
          lastUploadAt: now.subtract(const Duration(days: 90)),
        ),
      ],
    );
    expect(statusOf(tester, 'tablet'), startsWith('No photos copied'));
  });

  testWidgets('no devices says how one gets listed', (tester) async {
    await pumpPage(tester);
    expect(
      find.byKey(const ValueKey('backup_device_list_empty')),
      findsOneWidget,
    );
  });

  testWidgets('a failed load says so in plain words', (tester) async {
    await pumpPage(tester, listError: const ApiException(500));
    expect(
      find.text(
        Errors.message(const ApiException(500), 'check your photo backup'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('removing a device asks first', (tester) async {
    final forgotten = await pumpPage(
      tester,
      devices: const [PhotoBackupDevice(id: 'old-phone', platform: 'ios')],
    );
    final remove = find.byKey(const ValueKey('backup_device_forget_old-phone'));

    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('backup_device_forget_cancel')));
    await tester.pumpAndSettle();
    expect(forgotten, isEmpty);
    expect(remove, findsOneWidget);

    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('backup_device_forget_confirm')),
    );
    await tester.pumpAndSettle();
    expect(forgotten, ['old-phone']);
    expect(remove, findsNothing);
  });
}
