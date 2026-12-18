import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/transcode_format.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu_button.dart';
import 'package:quark_icons/quark_icons.dart';

FileNode _node(String path, {bool isDir = false}) => FileNode(
  name: path.split('/').last,
  size: 0,
  isDir: isDir,
  deviceName: '',
  devicePath: '',
  deviceSerial: 'SN1',
  dirPath: path,
);

/// The Files menu offers Convert video on a video file and opens the format
/// picker through the controller (#2277).
void main() {
  final listed = <(String, String?)>[];

  Future<void> openMenu(
    WidgetTester tester,
    FileNode item, {
    bool inArchive = false,
  }) async {
    final controller = FileBrowserController(
      listTranscodeFormats: (relPath, {serial}) async {
        listed.add((relPath, serial));
        return const [TranscodeFormat(format: 'mp4', label: 'MP4')];
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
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
    );
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
  }

  setUp(listed.clear);

  testWidgets('picking Convert video opens the format dialog', (tester) async {
    await openMenu(tester, _node('clips/trip.mov'));
    await tester.tap(find.text('Convert video'));
    await tester.pumpAndSettle();

    expect(listed, [('clips/trip.mov', 'SN1')]);
    expect(find.byKey(const ValueKey('transcode_format_mp4')), findsOneWidget);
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
}
