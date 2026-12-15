import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/takeout_import.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

FileNode _node(String path, {bool isDir = false}) => FileNode(
  name: path.split('/').last,
  size: 0,
  isDir: isDir,
  deviceName: '',
  devicePath: '',
  deviceSerial: 'SN1',
  dirPath: path,
);

/// The Files menu offers "Import into Photos" on a Google Takeout zip: the
/// Quark queues an import of the export it belongs to (#4446).
void main() {
  late List<(String, String?)> started;
  late List<FileMenuActionOutcome?> outcomes;

  setUp(() {
    started = [];
    outcomes = [];
  });

  tearDown(AppSettings.instance.clearApps);

  Future<void> openMenu(
    WidgetTester tester,
    FileNode item, {
    bool inArchive = false,
  }) async {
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
                outcomes.add(
                  await controller.handleFileAction(
                    node: node,
                    action: action,
                    context: context,
                  ),
                );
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

  testWidgets('queues the import of the export the zip belongs to', (
    tester,
  ) async {
    await openMenu(tester, _node('Downloads/takeout-20241201T101010Z-002.zip'));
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
    await openMenu(tester, _node('Downloads/takeout-20241201T101010Z-002.zip'));
    expect(
      find.byKey(const ValueKey('file_menu_importGooglePhotos')),
      findsNothing,
    );
  });

  testWidgets('is shown with photos grant (#4119)', (tester) async {
    AppSettings.instance.setApps([AppId.files, AppId.photos]);
    await openMenu(tester, _node('Downloads/takeout-20241201T101010Z-002.zip'));
    expect(
      find.byKey(const ValueKey('file_menu_importGooglePhotos')),
      findsOneWidget,
    );
  });
}
