import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';

const _node = FileNode(
  name: 'a.txt',
  size: 0,
  isDir: false,
  deviceName: '',
  devicePath: '',
  deviceSerial: '',
  dirPath: '/a.txt',
);

void main() {
  testWidgets('a canceled save reports nothing', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    Future<FileMenuActionOutcome?> run(String? saved) =>
        FileBrowserController(
          saveNode: ({required node}) async =>
              saved == null ? null : (savedAt: saved, locationKept: false),
        ).handleFileAction(
          node: _node,
          action: FileMenuAction.download,
          context: context,
        );

    expect(await run(null), isNull);
    expect((await run('/saved/a.txt'))?.message, 'Downloaded a.txt');

    // #4496: a file the Quark could not take the location out of says so.
    final kept =
        await FileBrowserController(
          saveNode: ({required node}) async =>
              (savedAt: '/saved/a.txt', locationKept: true),
        ).handleFileAction(
          node: _node,
          action: FileMenuAction.download,
          context: context,
        );
    expect(kept?.message, Errors.locationNotRemoved(_node.name));
  });

  testWidgets('a HEIC under Most compatible saves the JPEG copy (#4188)', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    const heic = FileNode(
      name: 'IMG_0001.HEIC',
      size: 0,
      isDir: false,
      deviceName: '',
      devicePath: '',
      deviceSerial: 'sd1',
      dirPath: '/Photos/IMG_0001.HEIC',
    );
    final asked = <String>[];
    Future<FileMenuActionOutcome?> run({
      required bool converts,
      bool converted = true,
      String? savedAt = '/saved',
    }) =>
        FileBrowserController(
          saveNode: ({required node}) async {
            asked.add('original');
            return (savedAt: '/saved/${node.name}', locationKept: false);
          },
          convertsDownload: (name) => converts,
          savePhotoAsJpeg:
              ({required path, required serial, required name, strip}) async {
                asked.add('jpeg $path $serial $name');
                return (
                  savedAt: savedAt,
                  fileName: converted ? 'IMG_0001.jpg' : name,
                  converted: converted,
                );
              },
        ).handleFileAction(
          node: heic,
          action: FileMenuAction.download,
          context: context,
        );

    expect((await run(converts: true))?.message, 'Downloaded IMG_0001.jpg');
    expect(asked, ['jpeg ${heic.apiPath} sd1 IMG_0001.HEIC']);

    asked.clear();
    expect(
      (await run(converts: true, converted: false))?.message,
      contains("can't convert IMG_0001.HEIC"),
    );
    expect(await run(converts: true, savedAt: null), isNull);

    asked.clear();
    expect((await run(converts: false))?.message, 'Downloaded IMG_0001.HEIC');
    expect(asked, ['original']);
  });

  test('a canceled archive or bytes save reports nothing', () async {
    final canceled = FileBrowserController(
      saveArchiveFile: (archive, entry, {serial, fileName}) async => null,
      saveBytesToFile: (bytes, name) async => null,
    );
    expect(
      await canceled.saveArchiveEntry('/z.zip', 'a.txt', name: 'a.txt'),
      isNull,
    );
    expect(await canceled.saveBytes(Uint8List(0), 'a.txt'), isNull);

    final saved = FileBrowserController(
      saveArchiveFile: (archive, entry, {serial, fileName}) async => '/x',
      saveBytesToFile: (bytes, name) async => '/x',
    );
    expect(
      await saved.saveArchiveEntry('/z.zip', 'a.txt', name: 'a.txt'),
      'Downloaded a.txt',
    );
    expect(await saved.saveBytes(Uint8List(0), 'a.txt'), 'Downloaded a.txt');
  });
}
