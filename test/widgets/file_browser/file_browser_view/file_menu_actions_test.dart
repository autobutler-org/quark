import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/models/takeout_import.dart';
import 'package:quark/models/transcode_format.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/calendar_import_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../../support/pump.dart';

FileNode _node(
  String path, {
  bool isDir = false,
  int size = 0,
  String serial = 'SN1',
}) => FileNode(
  name: path.split('/').last,
  size: size,
  isDir: isDir,
  deviceName: '',
  devicePath: '',
  deviceSerial: serial,
  dirPath: path,
);

Future<void> _openMenuButton(
  WidgetTester tester,
  FileNode item, {
  required FutureOr<void> Function(
    BuildContext context,
    FileNode node,
    FileMenuAction action,
  )
  onDispatchMenuAction,
  bool inArchive = false,
  ThemeData? theme,
}) async {
  await pumpApp(
    tester,
    FileMenuButton(
      menu: FileMenu(
        item: item,
        menuActions: FileBrowserView.defaultMenuActions,
        extractingPaths: const {},
        inArchive: inArchive,
        isSearchMode: false,
        onDispatchMenuAction: onDispatchMenuAction,
      ),
    ),
    theme: theme,
    brightness: Brightness.light,
    scaffold: true,
    settle: true,
  );
  await tester.tap(find.byIcon(QuarkIcons.more_vert));
  await tester.pumpAndSettle();
}

Future<GoRouter> _openRoutedMenuButton(
  WidgetTester tester,
  FileNode item, {
  required FileBrowserController controller,
  required RouteBase targetRoute,
  bool inArchive = false,
}) async {
  final router = await pumpRouted(
    tester,
    initialLocation: AppRoutes.files,
    theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
    routes: [
      GoRoute(
        path: AppRoutes.files,
        builder: (_, _) => Scaffold(
          body: FileMenuButton(
            menu: FileMenu(
              item: item,
              menuActions: FileBrowserView.defaultMenuActions,
              extractingPaths: const {},
              inArchive: inArchive,
              isSearchMode: false,
              onDispatchMenuAction: (context, node, action) =>
                  controller.handleFileAction(
                    node: node,
                    action: action,
                    context: context,
                  ),
            ),
          ),
        ),
      ),
      targetRoute,
    ],
  );
  await tester.tap(find.byIcon(QuarkIcons.more_vert));
  await tester.pumpAndSettle();
  return router;
}

void main() {
  tearDown(AppSettings.instance.clearApps);

  // Download names the format a Quark file saves in, with Other formats under
  // it; every other file keeps a plain Download (#6095).
  group('download formats', () {
    for (final (path, label) in [
      ('docs/Trip.qdoc', 'Download as Word'),
      ('docs/Budget.qsheet', 'Download as Excel'),
      ('docs/Talk.qslide', 'Download as PowerPoint'),
    ]) {
      testWidgets('$path offers $label and Other formats', (tester) async {
        final actions = <FileMenuAction>[];
        await _openMenuButton(
          tester,
          _node(path),
          onDispatchMenuAction: (_, _, action) => actions.add(action),
        );
        expect(find.text(label), findsOneWidget);
        expect(find.text('Download'), findsNothing);
        final download = tester.getRect(
          find.byKey(const ValueKey('file_menu_download')),
        );
        final formats = find.byKey(
          const ValueKey('file_menu_downloadOtherFormats'),
        );
        expect(tester.getRect(formats).top, greaterThanOrEqualTo(download.top));
        await tester.tap(formats);
        await tester.pumpAndSettle();
        expect(actions, [FileMenuAction.downloadOtherFormats]);
      });
    }

    for (final (name, item) in [
      ('a photo', _node('pics/cat.jpg')),
      ('a folder', _node('docs', isDir: true)),
    ]) {
      testWidgets('$name keeps a plain Download', (tester) async {
        await _openMenuButton(tester, item, onDispatchMenuAction: (_, _, _) {});
        expect(find.text('Download'), findsOneWidget);
        expect(find.text('Other formats…'), findsNothing);
      });
    }
  });

  // The Files menu offers "Add to calendar" on a calendar file: the app reads
  // the file, runs the calendar import on it and shows what the import did
  // (#5451).
  group('add to calendar', () {
    late List<(String, String?)> downloaded;
    late List<Uint8List> imported;
    late List<Object> failures;

    setUp(() {
      downloaded = [];
      imported = [];
      failures = [];
    });

    Future<void> openMenu(
      WidgetTester tester,
      FileNode item, {
      bool inArchive = false,
    }) {
      final controller = FileBrowserController(
        downloadFileBytes: (path, {serial}) async {
          downloaded.add((path, serial));
          return Uint8List.fromList([1, 2, 3]);
        },
        importCalendarFile: (bytes) async {
          imported.add(bytes);
          return const ICalImportResult(imported: 4, unchanged: 2);
        },
      );
      return _openMenuButton(
        tester,
        item,
        inArchive: inArchive,
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        onDispatchMenuAction: (context, node, action) async {
          try {
            await controller.handleFileAction(
              node: node,
              action: action,
              context: context,
            );
          } catch (e) {
            failures.add(e);
          }
        },
      );
    }

    const entry = ValueKey('file_menu_addToCalendar');

    testWidgets('imports the file and says what the import did', (
      tester,
    ) async {
      await openMenu(tester, _node('Documents/School.ICS', size: 512));
      expect(find.text('Add to calendar'), findsOneWidget);
      await tester.tap(find.byKey(entry));
      await tester.pumpAndSettle();

      expect(downloaded, [('Documents/School.ICS', 'SN1')]);
      expect(imported.single, [1, 2, 3]);
      expect(failures, isEmpty);
      expect(find.text('Added to calendar'), findsOneWidget);
      expect(find.text('School.ICS'), findsOneWidget);
      expect(find.text('4 added, 2 already here.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('calendar_file_added_done')));
      await tester.pumpAndSettle();
      expect(find.text('Added to calendar'), findsNothing);
    });

    testWidgets('refuses a file over the import limit without reading it', (
      tester,
    ) async {
      await openMenu(
        tester,
        _node('big.ics', size: CalendarImportConfig.maxFileBytes + 1),
      );
      await tester.tap(find.byKey(entry));
      await tester.pumpAndSettle();

      expect(downloaded, isEmpty);
      expect(imported, isEmpty);
      expect(
        const FileBrowserController().failureMessage(
          FileMenuAction.addToCalendar,
          failures.single,
        ),
        Errors.calendarFileTooLarge,
      );
    });

    test('a refusal reads as a sentence', () {
      expect(
        const FileBrowserController().failureMessage(
          FileMenuAction.addToCalendar,
          const ApiException(403),
        ),
        contains('add the calendar file'),
      );
    });

    for (final (why, item, inArchive) in [
      (
        'a file that is not a calendar file',
        _node('notes.txt', size: 512),
        false,
      ),
      ('a folder', _node('holidays.ics', isDir: true, size: 512), false),
      (
        'a calendar file inside an archive',
        _node('a/holidays.ics', size: 512),
        true,
      ),
    ]) {
      testWidgets('is not offered on $why', (tester) async {
        await openMenu(tester, item, inArchive: inArchive);
        expect(find.byKey(entry), findsNothing);
      });
    }

    testWidgets('is hidden without the calendar grant', (tester) async {
      AppSettings.instance.setApps([AppId.files]);
      await openMenu(tester, _node('holidays.ics', size: 512));
      expect(find.byKey(entry), findsNothing);
    });

    testWidgets('is shown with the calendar grant', (tester) async {
      AppSettings.instance.setApps([AppId.files, AppId.calendar]);
      await openMenu(tester, _node('holidays.ics', size: 512));
      expect(find.byKey(entry), findsOneWidget);
    });
  });

  // The Files menu offers Convert video on a video file and opens the format
  // picker through the controller (#2277).
  group('convert video', () {
    final listed = <(String, String?)>[];

    setUp(listed.clear);

    Future<void> openMenu(
      WidgetTester tester,
      FileNode item, {
      bool inArchive = false,
    }) {
      final controller = FileBrowserController(
        listTranscodeFormats: (relPath, {serial}) async {
          listed.add((relPath, serial));
          return const [TranscodeFormat(format: 'mp4', label: 'MP4')];
        },
      );
      return _openMenuButton(
        tester,
        item,
        inArchive: inArchive,
        onDispatchMenuAction: (context, node, action) => controller
            .handleFileAction(node: node, action: action, context: context),
      );
    }

    testWidgets('picking Convert video opens the format dialog', (
      tester,
    ) async {
      await openMenu(tester, _node('clips/trip.mov'));
      await tester.tap(find.text('Convert video'));
      await tester.pumpAndSettle();

      expect(listed, [('clips/trip.mov', 'SN1')]);
      expect(
        find.byKey(const ValueKey('transcode_format_mp4')),
        findsOneWidget,
      );
    });

    for (final (label, item, inArchive) in [
      ('a file that is not a video', _node('docs/notes.txt'), false),
      ('a folder', _node('clips.mp4', isDir: true), false),
      ('inside an archive', _node('clips/trip.mov'), true),
    ]) {
      testWidgets('is not offered on $label', (tester) async {
        await openMenu(tester, item, inArchive: inArchive);
        expect(find.text('Convert video'), findsNothing);
      });
    }
  });

  // The Files menu offers "Import into Photos" on a Google Takeout zip: the
  // Quark queues an import of the export it belongs to (#4446).
  group('import google photos', () {
    late List<(String, String?)> started;
    late List<FileMenuActionOutcome?> outcomes;

    setUp(() {
      started = [];
      outcomes = [];
    });

    Future<void> openMenu(
      WidgetTester tester,
      FileNode item, {
      bool inArchive = false,
    }) {
      final controller = FileBrowserController(
        startTakeoutImport: (path, {serial}) async {
          started.add((path, serial));
          return QueuedTakeoutImport(
            jobId: 1,
            deviceSerial: serial ?? '',
            relPath: 'Downloads/Google Photos',
            archives: [path],
          );
        },
      );
      return _openMenuButton(
        tester,
        item,
        inArchive: inArchive,
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        onDispatchMenuAction: (context, node, action) async {
          outcomes.add(
            await controller.handleFileAction(
              node: node,
              action: action,
              context: context,
            ),
          );
        },
      );
    }

    testWidgets('queues the import of the export the zip belongs to', (
      tester,
    ) async {
      await openMenu(
        tester,
        _node('Downloads/takeout-20241201T101010Z-002.zip'),
      );
      await tester.tap(
        find.byKey(const ValueKey('file_menu_importGooglePhotos')),
      );
      await tester.pumpAndSettle();

      expect(started, [('Downloads/takeout-20241201T101010Z-002.zip', 'SN1')]);
      expect(outcomes.single?.message, takeoutImportStartedMessage);
    });

    test('a refusal reads as a sentence', () {
      expect(
        const FileBrowserController().failureMessage(
          FileMenuAction.importGooglePhotos,
          const ApiException(403),
        ),
        contains('start the Google Photos import'),
      );
    });

    for (final (why, item, inArchive) in [
      ('a zip Takeout did not make', _node('Downloads/photos.zip'), false),
      ('a folder', _node('takeout-1.zip', isDir: true), false),
      ('a zip inside an archive', _node('a/takeout-1.zip'), true),
    ]) {
      testWidgets('is not offered on $why', (tester) async {
        await openMenu(tester, item, inArchive: inArchive);
        expect(find.text('Import into Photos'), findsNothing);
      });
    }

    testWidgets('is hidden without photos grant (#4119)', (tester) async {
      AppSettings.instance.setApps([AppId.files]);
      await openMenu(
        tester,
        _node('Downloads/takeout-20241201T101010Z-002.zip'),
      );
      expect(
        find.byKey(const ValueKey('file_menu_importGooglePhotos')),
        findsNothing,
      );
    });

    testWidgets('is shown with photos grant (#4119)', (tester) async {
      AppSettings.instance.setApps([AppId.files, AppId.photos]);
      await openMenu(
        tester,
        _node('Downloads/takeout-20241201T101010Z-002.zip'),
      );
      expect(
        find.byKey(const ValueKey('file_menu_importGooglePhotos')),
        findsOneWidget,
      );
    });
  });

  // The Files menu offers "Open as presentation" on a PowerPoint file: the
  // Quark imports it beside itself and the new presentation opens (#1171).
  group('open as presentation', () {
    late List<(String, String?)> imported;
    late Object? failure;

    setUp(() {
      imported = [];
      failure = null;
    });

    Future<GoRouter> openMenu(
      WidgetTester tester,
      FileNode item, {
      bool inArchive = false,
    }) => _openRoutedMenuButton(
      tester,
      item,
      inArchive: inArchive,
      controller: FileBrowserController(
        importPowerPoint: (path, {serial}) async {
          imported.add((path, serial));
          final f = failure;
          if (f != null) throw f;
          return (
            path: 'talks/Talk.qslide',
            slides: 2,
            warnings: const <({int slide, String message})>[],
          );
        },
      ),
      targetRoute: GoRoute(
        path: '${AppRoutes.slides}/:path(.*)',
        builder: (_, state) => Text('editor ${state.pathParameters['path']}'),
      ),
    );

    for (final name in ['Talk.pptx', 'Talk.pptm', 'Show.PPSX', 'Deck.odp']) {
      testWidgets('imports $name in place and opens the presentation', (
        tester,
      ) async {
        final router = await openMenu(tester, _node('talks/$name'));
        await tester.tap(
          find.byKey(const ValueKey('file_menu_openAsPresentation')),
        );
        await tester.pumpAndSettle();

        expect(imported, [('talks/$name', 'SN1')]);
        expect(
          router.state.uri.toString(),
          '/slides/talks/Talk.qslide?serial=SN1',
        );
      });
    }

    testWidgets('a refused import says why and stays put', (tester) async {
      failure = const ApiException(400);
      final router = await openMenu(tester, _node('talks/Talk.pptx'));
      await tester.tap(find.text('Open as presentation'));
      await tester.pumpAndSettle();
      expect(find.text(Errors.unreadablePowerPoint), findsOneWidget);
      expect(router.state.uri.toString(), AppRoutes.files);
    });

    for (final (why, item, inArchive) in [
      ('a legacy .ppt', _node('talks/Old.ppt'), false),
      ('a file that is not PowerPoint', _node('docs/notes.txt'), false),
      ('a folder', _node('Talk.pptx', isDir: true), false),
      ('a file inside an archive', _node('talks/Talk.pptx'), true),
    ]) {
      testWidgets('is not offered on $why', (tester) async {
        await openMenu(tester, item, inArchive: inArchive);
        expect(find.text('Open as presentation'), findsNothing);
      });
    }

    testWidgets('is hidden without slides grant (#4119)', (tester) async {
      AppSettings.instance.setApps([AppId.files]);
      await openMenu(tester, _node('talks/Talk.pptx'));
      expect(
        find.byKey(const ValueKey('file_menu_openAsPresentation')),
        findsNothing,
      );
    });

    testWidgets('is shown with slides grant (#4119)', (tester) async {
      AppSettings.instance.setApps([AppId.files, AppId.slides]);
      await openMenu(tester, _node('talks/Talk.pptx'));
      expect(
        find.byKey(const ValueKey('file_menu_openAsPresentation')),
        findsOneWidget,
      );
    });
  });

  // The Files menu offers "Read as a book" on `.txt` files: it opens the book
  // reader at `/read/<path>` (carrying `serial` on external drives), while
  // tapping a `.txt` file directly still opens the text/code viewer (#4911).
  group('read as book', () {
    Future<GoRouter> openMenu(
      WidgetTester tester,
      FileNode item, {
      bool inArchive = false,
    }) => _openRoutedMenuButton(
      tester,
      item,
      inArchive: inArchive,
      controller: FileBrowserController(),
      targetRoute: GoRoute(
        path: '${AppRoutes.bookReader}/:path(.*)',
        builder: (_, state) => Text('reader ${state.pathParameters['path']}'),
      ),
    );

    for (final name in ['novel.txt', 'CLASSIC.TXT']) {
      testWidgets('opens $name in the book reader on the internal drive', (
        tester,
      ) async {
        final router = await openMenu(tester, _node('books/$name', serial: ''));
        await tester.tap(find.byKey(const ValueKey('file_menu_readAsBook')));
        await tester.pumpAndSettle();

        expect(router.state.uri.toString(), '/read/books/$name');
      });
    }

    testWidgets('carries serial query parameter on an external drive', (
      tester,
    ) async {
      final router = await openMenu(
        tester,
        _node('novels/pride.txt', serial: 'USB-1'),
      );
      await tester.tap(find.text('Read as a book'));
      await tester.pumpAndSettle();

      expect(
        router.state.uri.toString(),
        '/read/novels/pride.txt?serial=USB-1',
      );
    });

    for (final (why, item, inArchive) in [
      ('a Markdown file', _node('docs/readme.md', serial: ''), false),
      ('an EPUB book', _node('books/novel.epub', serial: ''), false),
      ('a PDF file', _node('books/manual.pdf', serial: ''), false),
      ('an image', _node('photos/sunset.jpg', serial: ''), false),
      (
        'a folder ending in .txt',
        _node('notes.txt', isDir: true, serial: ''),
        false,
      ),
      ('a .txt inside an archive', _node('books/novel.txt', serial: ''), true),
    ]) {
      testWidgets('is not offered on $why', (tester) async {
        await openMenu(tester, item, inArchive: inArchive);
        expect(
          find.byKey(const ValueKey('file_menu_readAsBook')),
          findsNothing,
        );
        expect(find.text('Read as a book'), findsNothing);
      });
    }

    testWidgets('is hidden without books grant', (tester) async {
      AppSettings.instance.setApps([AppId.files]);
      await openMenu(tester, _node('books/novel.txt', serial: ''));
      expect(find.byKey(const ValueKey('file_menu_readAsBook')), findsNothing);
    });

    testWidgets('is shown with books grant', (tester) async {
      AppSettings.instance.setApps([AppId.files, AppId.books]);
      await openMenu(tester, _node('books/novel.txt', serial: ''));
      expect(
        find.byKey(const ValueKey('file_menu_readAsBook')),
        findsOneWidget,
      );
    });

    test('tapping a .txt file directly still opens the text/code viewer', () {
      expect(
        viewerRouteFor('novels/pride.txt'),
        AppRoutes.codeViewerPath('novels/pride.txt'),
      );
      expect(
        viewerRouteFor('novels/pride.txt', serial: 'USB-1'),
        AppRoutes.codeViewerPath('novels/pride.txt', serial: 'USB-1'),
      );
    });
  });

  // Files offers "Restore to this phone" on a phone backup folder and on any
  // folder inside one, and nowhere else (#4167).
  group('restore to phone', () {
    group('PhoneBackupConfig.isBackupFolder', () {
      for (final (path, want) in [
        ('users/ann/Phone backup', true),
        ('users/ann/Phone backup/Pixel 8/2024', true),
        ('/users/ann/Phone backup/', true),
        ('users/ann', false),
        ('users/ann/Photos/Phone backup', false),
        ('groups/fam/Phone backup', false),
        ('groups/fam/Shared library', false),
        ('groups/fam/Shared library/2026/08', false),
        ('groups/fam/Shared library/Phone backup', true),
        ('groups/fam/Shared library/Phone backup/Pixel 8/2026', true),
        ('Phone backup', false),
      ]) {
        test('$path is ${want ? '' : 'not '}one', () {
          expect(PhoneBackupConfig.isBackupFolder(path), want);
        });
      }
    });

    Future<List<String>> labelsFor(
      WidgetTester tester,
      FileNode item, {
      bool inArchive = false,
    }) async {
      late List<String> labels;
      final dispatched = <FileMenuAction>[];
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            final entries = FileMenu(
              item: item,
              menuActions: FileBrowserView.defaultMenuActions,
              extractingPaths: const {},
              inArchive: inArchive,
              isSearchMode: false,
              onDispatchMenuAction: (_, _, action) => dispatched.add(action),
            ).entries(context);
            labels = [for (final e in entries) e.label];
            for (final e in entries) {
              if (e.key == const ValueKey('file_menu_restoreToPhone')) {
                e.onSelected!();
              }
            }
            return const SizedBox();
          },
        ),
      );
      if (labels.contains('Restore to this phone')) {
        expect(dispatched, [FileMenuAction.restoreToPhone]);
      }
      return labels;
    }

    testWidgets('a phone backup folder offers it', (tester) async {
      expect(
        await labelsFor(
          tester,
          _node('users/ann/Phone backup/Pixel/2024', isDir: true),
        ),
        contains('Restore to this phone'),
      );
    });

    for (final (why, item, inArchive) in [
      ('a file', _node('users/ann/Phone backup/a.jpg', isDir: false), false),
      ('another folder', _node('users/ann/Photos', isDir: true), false),
      (
        'a folder inside an archive',
        _node('users/ann/Phone backup/x', isDir: true),
        true,
      ),
    ]) {
      testWidgets('is not offered on $why', (tester) async {
        expect(
          await labelsFor(tester, item, inArchive: inArchive),
          isNot(contains('Restore to this phone')),
        );
      });
    }
  });
}
