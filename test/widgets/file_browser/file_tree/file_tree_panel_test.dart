/// [FileTreePanel] maps [FileTreeController] into the package's
/// `QuarkFileTree` (#328): a dot per drive on a Quark with USB drives, the
/// file menu from the keyboard, lazy folder loads scoped to the drives in
/// view, and a huge folder that only builds the rows on screen.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/models/file_device.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/file_browser/file_tree/file_tree_panel.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/secure_storage.dart';

FileNode _node(
  String path, {
  bool isDir = false,
  String serial = '',
  List<FileDevice> devices = const [],
}) => FileNode(
  name: path.split('/').last,
  size: 1,
  isDir: isDir,
  deviceName: serial.isEmpty ? 'Internal' : 'USB stick',
  devicePath: '',
  deviceSerial: serial,
  dirPath: isDir ? '$path/' : path,
  devices: devices,
);

Future<void> _mount(
  WidgetTester tester,
  FileTreeController controller, {
  List<String> deviceSerials = const [''],
  ValueChanged<FileNode>? onSelectFile,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
      home: Scaffold(
        body: SizedBox(
          width: 320,
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => FileTreePanel(
              controller: controller,
              rootLabel: 'Files',
              isInitialLoad: false,
              isAdmin: true,
              extractingPaths: const {},
              deviceSerials: deviceSerials,
              onToggleFolder: controller.toggleFolder,
              onSelectFile: onSelectFile ?? controller.selectFile,
              onDispatchMenuAction: (_, _, _) {},
              onRetryRoot: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Finder _row(String id) => find.byKey(ValueKey('file_tree_row_$id'));

void main() {
  setUpAll(mockSecureStorage);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
  });

  testWidgets('colors each row by the drives it is on', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = FileTreeController(
      fetchFiles: (_, {serials}) async => [],
    );
    addTearDown(controller.dispose);
    controller.syncRootFiles('', [
      _node(
        'Photos',
        isDir: true,
        devices: const [
          FileDevice(serial: '', name: 'Internal'),
          FileDevice(serial: 'usb1', name: 'USB stick'),
        ],
      ),
      _node('backup.zip', serial: 'usb1'),
    ]);

    await _mount(tester, controller, deviceSerials: const ['', 'usb1']);

    expect(
      tester.getSemantics(_row(':Photos')).label,
      contains('On Internal, USB stick'),
    );
    expect(
      tester.getSemantics(_row('usb1:backup.zip')).label,
      contains('On USB stick'),
    );
    handle.dispose();
  });

  testWidgets('a single-drive Quark draws no drive dots', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = FileTreeController(
      fetchFiles: (_, {serials}) async => [],
    );
    addTearDown(controller.dispose);
    controller.syncRootFiles('', [_node('notes.txt')]);

    await _mount(tester, controller);

    expect(
      tester.getSemantics(_row(':notes.txt')).label,
      isNot(contains('On ')),
    );
    handle.dispose();
  });

  testWidgets(
    'the keyboard expands a folder on the drives in view and opens a file',
    (tester) async {
      final fetched = <(String, List<String>?)>[];
      final controller = FileTreeController(
        fetchFiles: (path, {serials}) async {
          fetched.add((path, serials));
          return [_node('docs/cv.pdf', serial: 'usb1')];
        },
      );
      addTearDown(controller.dispose);
      controller.configure(
        rootPath: '',
        serials: const ['usb1'],
        sortColumn: SortColumn.name,
        sortDirection: SortDirection.asc,
      );
      controller.syncRootFiles('', [
        _node('docs', isDir: true, serial: 'usb1'),
      ]);
      final opened = <FileNode>[];

      await _mount(
        tester,
        controller,
        deviceSerials: const ['', 'usb1'],
        onSelectFile: opened.add,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(fetched.single.$1, '/docs');
      expect(fetched.single.$2, ['usb1']);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(opened.single.apiPath, 'docs/cv.pdf');
      expect(opened.single.deviceSerial, 'usb1');
    },
  );

  testWidgets('Shift+F10 opens the file menu for the focused row', (
    tester,
  ) async {
    final controller = FileTreeController(
      fetchFiles: (_, {serials}) async => [],
    );
    addTearDown(controller.dispose);
    controller.syncRootFiles('', [_node('notes.txt')]);

    await _mount(tester, controller);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
  });

  testWidgets('a huge folder builds only the rows on screen', (tester) async {
    final controller = FileTreeController(
      fetchFiles: (_, {serials}) async => [],
    );
    addTearDown(controller.dispose);
    controller.syncRootFiles('', [
      for (var i = 0; i < 20000; i++)
        _node('file_${i.toString().padLeft(5, '0')}.txt'),
    ]);

    await _mount(tester, controller);

    expect(controller.entries.length, 20000);
    expect(
      find
          .byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('file_tree_row_'),
          )
          .evaluate()
          .length,
      lessThan(40),
    );
    expect(identical(controller.entries, controller.entries), isTrue);
  });
}
