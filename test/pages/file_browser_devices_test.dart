import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/file_browser_page.dart';
import 'package:quark/router.dart' as app;
import 'package:quark/router.dart' show AppRoutes;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/app_settings.dart';
import '../support/fake_quark_http.dart';
import '../support/pump.dart';

Map<String, Object?> _deviceJson(
  String name, {
  String serial = '',
  String role = 'unassigned',
}) => {
  'name': name,
  'role': role,
  'devicePath': '/dev/$name',
  'mountPoint': '/mnt/$name',
  'isInternal': serial.isEmpty,
  'isEnabled': true,
  if (serial.isNotEmpty) 'usbInfo': {'serial': serial},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  // #3191: a new folder on the Files page takes the destination an upload
  // would. Each test presses New folder on the real page and reads the
  // `POST /api/v1/files/folder` it sends, if any.
  group('destination device', () {
    late bool devicesListable;
    late String stickRole;
    late List<Uri> created;

    setUp(() async {
      devicesListable = true;
      stickRole = 'unassigned';
      created = [];
      answerWith((request) {
        final path = request.url.path;
        if (path.endsWith('/storage/devices/status')) {
          return devicesListable
              ? http.Response(
                  jsonEncode({
                    'devices': [
                      _deviceJson('Built-in'),
                      _deviceJson('Stick', serial: 'USB1', role: stickRole),
                    ],
                  }),
                  200,
                )
              : http.Response('{}', 500);
        }
        if (request.method == 'POST' && path.contains('/files/folder')) {
          created.add(request.url);
          return http.Response('{}', 200);
        }
        return http.Response(path.endsWith('/health') ? '{}' : '[]', 200);
      });
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
      );
      StorageService.invalidateDeviceCache();
    });

    tearDown(StorageService.invalidateDeviceCache);

    Future<void> pumpPage(WidgetTester tester) => pumpApp(
      tester,
      const FileBrowserPage(),
      // Room for both drives' chips and Record in the wide test font.
      size: const Size(1900, 1000),
      brightness: Brightness.light,
      settle: true,
    );

    Future<void> nameNewFolder(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('file_top_bar_new_folder')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).last, 'Trip');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    Future<void> drain(WidgetTester tester) =>
        tester.pump(const Duration(seconds: 4));

    testWidgets('a view filtered to one drive creates the folder there', (
      tester,
    ) async {
      await pumpPage(tester);
      await tester.tap(
        find.byKey(const ValueKey('file_top_bar_device_/dev/Built-in')),
      );
      await tester.pumpAndSettle();
      await nameNewFolder(tester);

      expect(find.text('Upload to device'), findsNothing);
      expect(created.single.queryParameters, {'serial': 'USB1'});
      await drain(tester);
    });

    testWidgets('a view of every drive with no default asks which one, and '
        'says why', (tester) async {
      await pumpPage(tester);
      await nameNewFolder(tester);

      expect(find.text('Upload to device'), findsOneWidget);
      expect(find.text(noDefaultDeviceNotice), findsOneWidget);
      expect(created, isEmpty);

      await tester.tap(find.byKey(const ValueKey('upload_target_1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('upload_target_confirm')));
      await tester.pumpAndSettle();

      expect(created.single.queryParameters, {'serial': 'USB1'});
      await drain(tester);
    });

    testWidgets('a default storage device takes the folder without asking', (
      tester,
    ) async {
      stickRole = 'default-storage';
      await pumpPage(tester);
      await nameNewFolder(tester);

      expect(find.text('Upload to device'), findsNothing);
      expect(created.single.queryParameters, {'serial': 'USB1'});
      await drain(tester);
    });

    testWidgets('choosing a device asks even with a default, and says '
        'nothing about it', (tester) async {
      stickRole = 'default-storage';
      await pumpPage(tester);
      await tester.tap(
        find.byKey(const ValueKey('file_top_bar_new_folder_choose')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).last, 'Trip');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.text('Upload to device'), findsOneWidget);
      expect(find.byKey(const ValueKey('upload_target_notice')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('upload_target_0')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('upload_target_confirm')));
      await tester.pumpAndSettle();

      expect(created.single.queryParameters, isNot(contains('serial')));
      await drain(tester);
    });

    testWidgets('on a phone, a long press on New folder chooses the device', (
      tester,
    ) async {
      stickRole = 'default-storage';
      await pumpApp(
        tester,
        const FileBrowserPage(),
        size: const Size(400, 800),
        brightness: Brightness.light,
        settle: true,
      );
      await tester.tap(find.byType(QuarkCreateFab));
      await tester.pumpAndSettle();
      await tester.longPress(find.widgetWithText(ListTile, 'New folder'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).last, 'Trip');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.text('Upload to device'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('upload_target_cancel')));
      await tester.pumpAndSettle();
      expect(created, isEmpty);
      await drain(tester);
    });

    testWidgets('no folder is created when the drives cannot be listed', (
      tester,
    ) async {
      await pumpPage(tester);
      devicesListable = false;
      await nameNewFolder(tester);

      expect(created, isEmpty);
      expect(
        find.text(Errors.message(ApiException(500, ''), 'create the folder')),
        findsOneWidget,
      );
      await drain(tester);
    });
  });

  // The Files device chips send their selection as `serial=` values; the
  // internal drive's is blank and must survive into the query (#3201).
  group('device filter', () {
    setUp(() => answerRaw(200, '[]'));

    final calls = <String, Future<void> Function(List<String>?)>{
      'getFiles': (s) => FilesService.getFiles('', serials: s),
      'searchFiles': (s) => FilesService.searchFiles('a', serials: s),
      'getFilesByType': (s) => FilesService.getFilesByType('qdoc', serials: s),
      'getRecentFiles': (s) => FilesService.getRecentFiles(serials: s),
    };

    for (final MapEntry(key: name, value: call) in calls.entries) {
      group(name, () {
        test('sends the internal drive as a blank serial', () async {
          await call(['', 'USB1']);
          expect(requests.single.url.queryParametersAll['serial'], [
            '',
            'USB1',
          ]);
        });

        test('built-in storage alone is still a filter', () async {
          await call(['']);
          expect(requests.single.url.queryParametersAll['serial'], ['']);
        });

        test('no selection sends no filter', () async {
          await call(null);
          await call(const []);
          for (final request in requests) {
            expect(
              request.url.queryParametersAll.containsKey('serial'),
              isFalse,
            );
          }
        });
      });
    }
  });

  // #3727: a share on a USB drive opens on that drive. Picking it in Shared
  // with me used to keep only its path, so the stat asked the internal drive,
  // which has no such file.
  group('shared root serial', () {
    setUp(() async {
      answerWith((request) {
        final url = request.url;
        if (url.path.endsWith('/storage/devices/status')) {
          return http.Response(
            jsonEncode({
              'devices': [_deviceJson('A'), _deviceJson('B', serial: 'ABC123')],
            }),
            200,
          );
        }
        if (url.path.endsWith('$apiBasePath/access/mine')) {
          return http.Response(
            jsonEncode({
              'items': [
                for (final relPath in ['bob/report.pdf', 'bob/Trip'])
                  {
                    'relPath': relPath,
                    'deviceSerial': 'ABC123',
                    'level': 'read',
                    'owner': 'bob',
                  },
              ],
            }),
            200,
          );
        }
        if (url.path.endsWith('$apiBasePath/files/stat')) {
          if (url.queryParameters['serial'] != 'ABC123') {
            return http.Response('{"error":"not found"}', 404);
          }
          final isDir = !url.queryParameters['filePath']!.endsWith('.pdf');
          return http.Response(
            jsonEncode({
              'isDir': isDir,
              'fileType': isDir ? 'folder' : 'pdf',
              'name': isDir ? 'Trip' : 'report.pdf',
            }),
            200,
          );
        }
        return http.Response(url.path.endsWith('/health') ? '{}' : '[]', 200);
      });
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        username: 'alice',
      );
      StorageService.invalidateDeviceCache();
    });

    tearDown(() async {
      await AppSettings.instance.setUsername(null);
      StorageService.invalidateDeviceCache();
    });

    Future<GoRouter> pickShare(WidgetTester tester, String relPath) async {
      final router = await pumpRouted(
        tester,
        size: const Size(1600, 1000),
        brightness: Brightness.light,
        settle: false,
        initialLocation: '/files',
        routes: [
          GoRoute(
            path: '/view/:path(.*)',
            builder: (_, _) => const Scaffold(body: Text('viewer')),
          ),
          app.router.configuration.routes.whereType<GoRoute>().firstWhere(
            (route) => route.path == AppRoutes.files,
          ),
        ],
      );
      await tester.pump(const Duration(seconds: 1));

      await tester.tap(
        find.byKey(const ValueKey('file_shortcut_shared_with_me')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('shared_root_$relPath')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      return router;
    }

    testWidgets('a shared file on a USB drive opens on that drive', (
      tester,
    ) async {
      final router = await pickShare(tester, 'bob/report.pdf');

      final stats = requests.where(
        (r) => r.url.path.endsWith('$apiBasePath/files/stat'),
      );
      expect(
        stats.map((r) => r.url.queryParameters['serial']),
        contains('ABC123'),
      );
      final location = router.routeInformationProvider.value.uri;
      expect(location.path, '/view/bob/report.pdf');
      expect(location.queryParameters['serial'], 'ABC123');
    });

    testWidgets('a shared folder on a USB drive lists only that drive', (
      tester,
    ) async {
      final router = await pickShare(tester, 'bob/Trip');

      expect(
        router.routeInformationProvider.value.uri.toString(),
        '/files/bob/Trip?serial=ABC123',
      );
      final listings = requests.where(
        (r) =>
            r.url.path.endsWith('$apiBasePath/files') &&
            r.url.queryParameters['rootDir'] == 'bob/Trip',
      );
      expect(listings, isNotEmpty);
      expect(
        listings.map((r) => r.url.queryParametersAll['serial']),
        everyElement(['ABC123']),
      );
    });
  });
}
