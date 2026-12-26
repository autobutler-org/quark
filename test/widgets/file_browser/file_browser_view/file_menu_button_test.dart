import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu_button.dart';
import 'package:quark_icons/quark_icons.dart';

class _FakeBuildContext extends Fake implements BuildContext {}

FileNode _folder(String path, {String serial = ''}) => FileNode(
  name: '${path.split('/').last}/',
  size: 0,
  isDir: true,
  deviceName: '',
  devicePath: '',
  deviceSerial: serial,
  dirPath: path,
);

FileMenu _menuFor(FileNode item, {bool isAdmin = false}) => FileMenu(
  item: item,
  menuActions: FileBrowserView.defaultMenuActions,
  extractingPaths: const {},
  inArchive: false,
  isSearchMode: false,
  isAdmin: isAdmin,
  onDispatchMenuAction: (_, _, _) {},
);

/// A member may not move or delete a home or group folder itself (#2016), so
/// the menu does not offer to; the Quark refuses it either way. Nobody is
/// offered Share on the `users` or `groups` folder, since a grant there would
/// expose every home or every group folder.
void main() {
  const fullMenu = ['Download', 'Move/Rename', 'Share…', 'Tags', 'Delete'];
  const adminRootMenu = ['Download', 'Move/Rename', 'Delete'];
  const memberHomeMenu = ['Download', 'Share…', 'Tags'];

  final cases =
      <(String name, String path, String serial, bool isAdmin, List<String>)>[
        (
          "hides Move/Rename and Delete on a member's home",
          'users/bob',
          '',
          false,
          memberHomeMenu,
        ),
        (
          'offers only Download on the users folder to a member',
          'users',
          '',
          false,
          ['Download'],
        ),
        (
          'keeps them on the users folder for an admin, without Share',
          'users',
          '',
          true,
          adminRootMenu,
        ),
        (
          'offers Share on a users folder on a USB drive',
          'users',
          'USB1',
          false,
          fullMenu,
        ),
        (
          'keeps them on what is inside a home',
          'users/bob/Documents',
          '',
          false,
          fullMenu,
        ),
        ('keeps them on a home for an admin', 'users/bob', '', true, fullMenu),
        (
          'keeps them on users/<name> on a USB drive',
          'users/bob',
          'USB1',
          false,
          fullMenu,
        ),
        (
          "hides Move/Rename and Delete on a member's group folder",
          'groups/Family',
          '',
          false,
          memberHomeMenu,
        ),
        (
          'offers only Download on the groups folder to a member',
          'groups',
          '',
          false,
          ['Download'],
        ),
        (
          'keeps them on the groups folder for an admin, without Share',
          'groups',
          '',
          true,
          adminRootMenu,
        ),
        (
          'keeps them on what is inside a group folder',
          'groups/Family/Photos',
          '',
          false,
          fullMenu,
        ),
        (
          'keeps them on a group folder for an admin',
          'groups/Family',
          '',
          true,
          fullMenu,
        ),
        (
          'keeps them on groups/<name> on a USB drive',
          'groups/Family',
          'USB1',
          false,
          fullMenu,
        ),
      ];

  for (final (name, path, serial, isAdmin, expected) in cases) {
    test(name, () {
      final entries = _menuFor(
        _folder(path, serial: serial),
        isAdmin: isAdmin,
      ).entries(_FakeBuildContext());
      expect(entries.map((e) => e.label).toList(), expected);
    });
  }

  testWidgets('FileMenuButton opens FileMenu entries in a popup menu', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FileMenuButton(menu: _menuFor(_folder('users/bob/Documents'))),
        ),
      ),
    );
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();

    final labels = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(PopupMenuItem<int>),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data!)
        .toList();
    expect(labels, fullMenu);
  });
}
