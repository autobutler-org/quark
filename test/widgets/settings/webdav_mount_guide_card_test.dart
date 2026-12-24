// cspell:ignore DAVx5 davs

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/settings/webdav_mount_guide_card.dart';

Future<void> _pumpCard(
  WidgetTester tester, {
  Size viewport = const Size(1280, 800),
  String serverOrigin = 'https://quark.local/',
  String username = 'alex',
  List<WebdavDriveAddress> drives = const [],
  bool windowsCertificateSupported = false,
  WebdavMountPlatform initialPlatform = WebdavMountPlatform.mac,
  Future<void> Function(String text)? onCopy,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: WebdavMountGuideCard(
            serverOrigin: serverOrigin,
            username: username,
            drives: drives,
            windowsCertificateSupported: windowsCertificateSupported,
            initialPlatform: initialPlatform,
            onCopy: onCopy ?? (_) async {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows normalized addresses, USB drives, and copies values', (
    tester,
  ) async {
    final copied = <String>[];
    await _pumpCard(
      tester,
      drives: const [
        WebdavDriveAddress(name: 'Backup Drive', serial: 'USB-42'),
      ],
      onCopy: (text) async => copied.add(text),
    );

    expect(find.byKey(const ValueKey('webdav_mount_guide_card')), findsOne);
    expect(find.text('https://quark.local/dav/files/'), findsOneWidget);
    expect(
      find.text('https://quark.local/dav/files/users/alex/'),
      findsOneWidget,
    );
    expect(find.text('https://quark.local/dav/drives/USB-42/'), findsOneWidget);
    expect(find.text('alex'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('webdav_copy_all_files')));
    await tester.tap(find.byKey(const ValueKey('webdav_copy_home')));
    await tester.tap(find.byKey(const ValueKey('webdav_copy_username')));
    await tester.tap(find.byKey(const ValueKey('webdav_copy_drive_USB-42')));
    await tester.pumpAndSettle();

    expect(copied, [
      'https://quark.local/dav/files/',
      'https://quark.local/dav/files/users/alex/',
      'alex',
      'https://quark.local/dav/drives/USB-42/',
    ]);
  });

  testWidgets(
    'switches plain-words steps across Mac, Android, Linux, Windows',
    (tester) async {
      await _pumpCard(tester);

      // Default Mac (Finder) steps.
      expect(find.textContaining('Connect to Server'), findsOneWidget);
      expect(find.textContaining('RFC'), findsNothing);
      expect(find.textContaining('Basic Auth'), findsNothing);

      // Android steps.
      await tester.tap(find.byKey(const ValueKey('webdav_platform_android')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Material Files'), findsOneWidget);
      expect(find.textContaining('DAVx5'), findsOneWidget);

      // Linux steps include davs:// address.
      await tester.tap(find.byKey(const ValueKey('webdav_platform_linux')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('davs://quark.local/dav/files/'),
        findsOneWidget,
      );

      // Windows steps note certificate trust and 50 MB download limit.
      await tester.tap(find.byKey(const ValueKey('webdav_platform_windows')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Map network drive'), findsOneWidget);
      expect(find.textContaining('50 MB'), findsOneWidget);
    },
  );

  testWidgets('renders cleanly on narrow phone viewport without overflow', (
    tester,
  ) async {
    await _pumpCard(
      tester,
      viewport: const Size(360, 640),
      drives: const [WebdavDriveAddress(name: 'Photos USB', serial: 'DISK-9')],
    );

    expect(find.byKey(const ValueKey('webdav_mount_guide_card')), findsOne);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'omits personal folder and username rows when username is empty',
    (tester) async {
      await _pumpCard(tester, username: '');

      expect(find.byKey(const ValueKey('webdav_address_all_files')), findsOne);
      expect(find.byKey(const ValueKey('webdav_address_home')), findsNothing);
      expect(find.byKey(const ValueKey('webdav_username')), findsNothing);
    },
  );
}
