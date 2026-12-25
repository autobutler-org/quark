import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/calendar_import_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

FileNode _node(String path, {bool isDir = false, int size = 512}) => FileNode(
  name: path.split('/').last,
  size: size,
  isDir: isDir,
  deviceName: '',
  devicePath: '',
  deviceSerial: 'SN1',
  dirPath: path,
);

/// The Files menu offers "Add to calendar" on a calendar file: the app reads
/// the file, runs the calendar import on it and shows what the import did
/// (#5451).
void main() {
  late List<(String, String?)> downloaded;
  late List<Uint8List> imported;
  late List<Object> failures;

  setUp(() {
    downloaded = [];
    imported = [];
    failures = [];
  });

  tearDown(AppSettings.instance.clearApps);

  Future<void> openMenu(
    WidgetTester tester,
    FileNode item, {
    bool inArchive = false,
  }) async {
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
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: FileMenuButton(
            menu: FileMenu(
              item: item,
              menuActions: FileBrowserView.defaultMenuActions,
              extractingPaths: const {},
              inArchive: inArchive,
              isSearchMode: false,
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
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
  }

  const entry = ValueKey('file_menu_addToCalendar');

  testWidgets('imports the file and says what the import did', (tester) async {
    await openMenu(tester, _node('Documents/School.ICS'));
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
    ('a file that is not a calendar file', _node('notes.txt'), false),
    ('a folder', _node('holidays.ics', isDir: true), false),
    ('a calendar file inside an archive', _node('a/holidays.ics'), true),
  ]) {
    testWidgets('is not offered on $why', (tester) async {
      await openMenu(tester, item, inArchive: inArchive);
      expect(find.byKey(entry), findsNothing);
    });
  }

  testWidgets('is hidden without the calendar grant', (tester) async {
    AppSettings.instance.setApps([AppId.files]);
    await openMenu(tester, _node('holidays.ics'));
    expect(find.byKey(entry), findsNothing);
  });

  testWidgets('is shown with the calendar grant', (tester) async {
    AppSettings.instance.setApps([AppId.files, AppId.calendar]);
    await openMenu(tester, _node('holidays.ics'));
    expect(find.byKey(entry), findsOneWidget);
  });
}
