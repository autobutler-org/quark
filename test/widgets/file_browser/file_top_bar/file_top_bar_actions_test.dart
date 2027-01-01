import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_path_row.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_upload_chip.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_views_menu.dart';
import 'package:quark/widgets/file_browser/file_top_bar/view_grouping_copy.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../../support/file_top_bar.dart';
import '../../../support/pump.dart';
import '../../../support/tap_target_guidelines.dart';

StorageDevice _device(String name) => StorageDevice(
  name: name,
  devicePath: '/dev/$name',
  mountPoint: '/mnt/$name',
  fileSystem: 'ext4',
  totalBytes: 1,
  usedBytes: 0,
  availableBytes: 1,
  isInternal: false,
  isEnabled: true,
);

Future<void> _pumpScaffoldBar(
  WidgetTester tester,
  PreferredSizeWidget appBar, {
  required Size size,
  Brightness brightness = Brightness.light,
  ThemeData? theme,
  bool settle = false,
}) async {
  setViewport(tester, size);
  await tester.pumpWidget(
    MaterialApp(
      theme:
          theme ??
          QuarkTheme.from(
            QuarkThemeColor.classic.tokensFor(brightness),
            brightness,
          ),
      home: Scaffold(appBar: appBar),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  // #4930: a wide Files bar offers Record beside New file where the platform
  // records, and gives the chips way to the menu sooner to make room for it.
  group('record', () {
    final record = find.byKey(const ValueKey('file_top_bar_record'));
    final newFile = find.byKey(const ValueKey('file_top_bar_new_file'));
    final roomy = Size(
      FileTopBarPathRow.collapseBreakpointFor(null, canRecord: true) + 40,
      800,
    );

    Future<void> pumpBar(
      WidgetTester tester,
      Size size, {
      VoidCallback? onRecordPressed,
    }) => _pumpScaffoldBar(
      tester,
      testFileTopBar(onStartSelection: () {}, onRecordPressed: onRecordPressed),
      size: size,
      theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
    );

    testWidgets('Record is a labeled chip with a tooltip that calls out', (
      tester,
    ) async {
      var pressed = 0;
      await pumpBar(tester, roomy, onRecordPressed: () => pressed++);

      expect(record, findsOneWidget);
      expect(
        find.descendant(of: record, matching: find.text('Record')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: record, matching: find.byIcon(QuarkIcons.mic)),
        findsOneWidget,
      );
      expect(find.byTooltip('Record a voice memo'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(record);
      expect(pressed, 1);
    });

    testWidgets('a platform that does not record has no Record', (
      tester,
    ) async {
      await pumpBar(tester, roomy);

      expect(newFile, findsOneWidget);
      expect(record, findsNothing);
    });

    testWidgets('with Record, the chips give way at a wider bar', (
      tester,
    ) async {
      // 1280 fits the chips without Record, but not with it.
      await pumpBar(tester, const Size(1280, 800), onRecordPressed: () {});

      expect(record, findsNothing);
      expect(newFile, findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  // #2603, #2605: the compact Views menu's rows are 48dp, and the layout rows
  // say which one is chosen.
  group('views menu', () {
    for (final size in [narrowViewport, wideViewport]) {
      final label = size == narrowViewport ? 'narrow' : 'wide';
      testWidgets('every row is a labeled 48dp target ($label)', (
        tester,
      ) async {
        await pumpApp(
          tester,
          Center(
            child: SizedBox(
              width: 300,
              child: FileTopBarViewsMenu(
                viewMode: FileBrowserViewMode.grid,
                isUnifiedView: false,
                onViewModeChanged: (_) {},
                onToggleUnifiedView: () {},
                devices: [_device('sda'), _device('sdb')],
                activeDevicePaths: const {'/dev/sda'},
                onDeviceToggled: (_) {},
                columns: const {FileListColumn.modified},
                onColumnToggled: (_, _) {},
              ),
            ),
          ),
          size: size,
          brightness: Brightness.light,
          scaffold: true,
        );

        final handle = tester.ensureSemantics();
        expect(
          tester
              .getSemantics(
                find.byKey(const ValueKey('file_top_bar_views_grid')),
              )
              .flagsCollection
              .isSelected,
          Tristate.isTrue,
        );
        expect(
          tester
              .getSemantics(
                find.byKey(const ValueKey('file_top_bar_views_list')),
              )
              .flagsCollection
              .isSelected,
          Tristate.isFalse,
        );
        expect(
          find.byKey(const ValueKey('file_top_bar_views_tree')),
          size == wideViewport ? findsOneWidget : findsNothing,
        );
        handle.dispose();

        await expectTapTargetGuidelines(tester);
      });

      // #1566: the compact layout's column picker.
      testWidgets('a Columns section checks and toggles the columns ($label)', (
        tester,
      ) async {
        final toggles = <(FileListColumn, bool)>[];
        Future<void> pump({required bool enabled}) => pumpApp(
          tester,
          SingleChildScrollView(
            child: FileTopBarViewsMenu(
              viewMode: FileBrowserViewMode.list,
              isUnifiedView: true,
              onViewModeChanged: (_) {},
              onToggleUnifiedView: () {},
              columns: const {FileListColumn.modified, FileListColumn.size},
              onColumnToggled: enabled
                  ? (column, visible) => toggles.add((column, visible))
                  : null,
            ),
          ),
          size: size,
          brightness: Brightness.light,
          scaffold: true,
        );
        Finder box(FileListColumn column) =>
            find.byKey(ValueKey('file_top_bar_views_column_${column.name}'));

        await pump(enabled: true);
        expect(tester.takeException(), isNull);
        expect(find.text('COLUMNS'), findsOneWidget);
        for (final column in FileListColumn.values) {
          expect(
            tester.widget<CheckboxListTile>(box(column)).value,
            column == FileListColumn.modified || column == FileListColumn.size,
            reason: column.name,
          );
        }

        await tester.tap(box(FileListColumn.device));
        await tester.tap(box(FileListColumn.modified));
        expect(toggles, [
          (FileListColumn.device, true),
          (FileListColumn.modified, false),
        ]);

        // Nothing to call: the grid, which has no columns to choose.
        await pump(enabled: false);
        await tester.tap(box(FileListColumn.kind));
        expect(toggles, hasLength(2));
      });
    }

    // #3939: the grouping switch's label and its state describe the same thing,
    // so a mode it names is never shown off while that mode is on screen.
    for (final unified in [true, false]) {
      final mode = unified ? 'unified' : 'per-device';
      testWidgets('the grouping switch agrees with the view ($mode)', (
        tester,
      ) async {
        var toggles = 0;
        await pumpApp(
          tester,
          SingleChildScrollView(
            child: FileTopBarViewsMenu(
              viewMode: FileBrowserViewMode.list,
              isUnifiedView: unified,
              onViewModeChanged: (_) {},
              onToggleUnifiedView: () => toggles++,
            ),
          ),
          size: narrowViewport,
          brightness: Brightness.light,
          scaffold: true,
        );
        final grouping = find.byKey(
          const ValueKey('file_top_bar_views_grouping'),
        );

        final handle = tester.ensureSemantics();
        final data = tester.getSemantics(grouping).getSemanticsData();
        expect(data.label, contains('Per-device'));
        expect(data.label, contains(ViewGroupingCopy.perDevice));
        expect(
          data.flagsCollection.isToggled,
          unified ? Tristate.isFalse : Tristate.isTrue,
        );
        handle.dispose();

        await tester.tap(grouping);
        expect(toggles, 1);
      });
    }
  });

  // The search field reports the query being typed before the debounced search
  // runs, so the result banner can follow the field (#2098).
  group('search', () {
    Future<void> pumpBar(
      WidgetTester tester, {
      required ValueChanged<String> onSearchChanged,
      ValueChanged<String>? onSearchDraft,
      VoidCallback? onSearchClosed,
    }) => _pumpScaffoldBar(
      tester,
      testFileTopBar(
        onSearchChanged: onSearchChanged,
        onSearchDraft: onSearchDraft,
        onSearchClosed: onSearchClosed,
      ),
      size: const Size(1400, 900),
      settle: true,
    );

    testWidgets('the draft callback fires before the debounced search', (
      tester,
    ) async {
      final drafts = <String>[];
      final commits = <String>[];
      await pumpBar(
        tester,
        onSearchDraft: drafts.add,
        onSearchChanged: commits.add,
      );

      await tester.tap(find.byTooltip('Search'));
      await tester.pump();

      await tester.enterText(find.byType(TextField), ' mountain ');

      expect(drafts, ['mountain']);
      expect(commits, isEmpty);

      await tester.pump(const Duration(milliseconds: 349));
      expect(commits, isEmpty);

      await tester.pump(const Duration(milliseconds: 1));
      expect(commits, ['mountain']);
    });

    testWidgets(
      'clearing the field reports an empty draft and does not search',
      (tester) async {
        final drafts = <String>[];
        final commits = <String>[];
        var closes = 0;
        await pumpBar(
          tester,
          onSearchDraft: drafts.add,
          onSearchChanged: commits.add,
          onSearchClosed: () => closes++,
        );

        await tester.tap(find.byTooltip('Search'));
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'family');
        await tester.pump(const Duration(milliseconds: 350));
        expect(commits, ['family']);

        await tester.enterText(find.byType(TextField), '');

        expect(drafts, ['family', '']);
        expect(closes, 1);
        expect(commits, ['family']);

        await tester.pump(const Duration(milliseconds: 350));
        expect(commits, ['family']);
      },
    );
  });

  // #2057: Files has had multi-select and batch delete since #986, entered by
  // long-pressing a row. A mouse does not long-press, so on the web the whole
  // feature was invisible and Files looked like it had no bulk actions at all.
  // The toolbar now offers the same entry point a pointer can reach.
  group('select', () {
    Future<void> pumpBar(
      WidgetTester tester, {
      VoidCallback? onStartSelection,
    }) => _pumpScaffoldBar(
      tester,
      testFileTopBar(onStartSelection: onStartSelection),
      size: const Size(1400, 900),
      settle: true,
    );

    testWidgets('the toolbar can start a selection', (tester) async {
      var starts = 0;
      await pumpBar(tester, onStartSelection: () => starts++);

      final select = find.byKey(const ValueKey('file_top_bar_select'));
      expect(select, findsOneWidget);
      expect(find.byTooltip('Select'), findsOneWidget);

      await tester.tap(select);
      await tester.pump();

      expect(starts, 1);
    });

    testWidgets('nothing is offered where selecting makes no sense', (
      tester,
    ) async {
      await pumpBar(tester);

      expect(find.byKey(const ValueKey('file_top_bar_select')), findsNothing);
    });
  });

  // Folder upload gets no button of its own (#1615): to the user "upload" is
  // one action, and whether they picked a file or a folder is a property of
  // what they chose. The platform still forces a choice — no picker we can
  // reach offers files and folders in one pass — so it lives inside the Upload
  // action rather than beside it in the toolbar.
  //
  // iOS adds Photos as a third source (#1797): its document picker is the
  // Files app and cannot see the Camera Roll, so Photos is listed first.
  group('upload', () {
    Future<void> pumpBar(
      WidgetTester tester, {
      required VoidCallback onUpload,
      VoidCallback? onUploadPhotos,
      VoidCallback? onUploadFolder,
      VoidCallback? onCancelUpload,
      VoidCallback? onShowProgress,
      bool isUploading = false,
      int uploadTotal = 0,
      int uploadCompleted = 0,
    }) => _pumpScaffoldBar(
      tester,
      testFileTopBar(
        isUploading: isUploading,
        uploadTotal: uploadTotal,
        uploadCompleted: uploadCompleted,
        onUploadPressed: onUpload,
        onUploadPhotosPressed: onUploadPhotos,
        onUploadFolderPressed: onUploadFolder,
        onCancelUploadPressed: onCancelUpload,
        onShowUploadProgressPressed: onShowProgress,
      ),
      // Wide enough that the bar lays out its full action row rather than a
      // compact variant.
      size: const Size(1400, 900),
      settle: true,
    );

    testWidgets('the toolbar never grows a second upload button', (
      tester,
    ) async {
      await pumpBar(tester, onUpload: () {}, onUploadFolder: () {});

      expect(find.text('Upload'), findsOneWidget);
      // No "Upload folder" sitting next to it, and no chooser until asked for.
      expect(find.text('Upload folder'), findsNothing);
      expect(find.byType(MenuItemButton), findsNothing);
    });

    testWidgets('Upload offers files and folders where folders are supported', (
      tester,
    ) async {
      var files = 0;
      var folders = 0;
      await pumpBar(
        tester,
        onUpload: () => files++,
        onUploadFolder: () => folders++,
      );

      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();

      // widgetWithText, not text: the bar has its own "Files" branding and a
      // "New folder" chip, so the assertion has to name the menu.
      expect(find.widgetWithText(MenuItemButton, 'Files'), findsOneWidget);
      expect(find.widgetWithText(MenuItemButton, 'Folder'), findsOneWidget);
      expect(files, 0, reason: 'opening the chooser must not start an upload');

      await tester.tap(find.widgetWithText(MenuItemButton, 'Folder'));
      await tester.pumpAndSettle();
      expect(folders, 1);
      expect(files, 0);
    });

    testWidgets('Files in the chooser runs the ordinary file upload', (
      tester,
    ) async {
      var files = 0;
      await pumpBar(tester, onUpload: () => files++, onUploadFolder: () {});

      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, 'Files'));
      await tester.pumpAndSettle();

      expect(files, 1);
    });

    testWidgets('without extra sources Upload goes straight to files', (
      tester,
    ) async {
      // Android / desktop-without-folder: the chooser would only ever offer
      // one real option. Upload behaves exactly as it always has.
      var files = 0;
      await pumpBar(tester, onUpload: () => files++);

      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();

      expect(files, 1);
      expect(find.byType(MenuItemButton), findsNothing);
    });

    testWidgets('iOS Upload offers Photos first, then Files', (tester) async {
      var photos = 0;
      var files = 0;
      await pumpBar(
        tester,
        onUpload: () => files++,
        onUploadPhotos: () => photos++,
      );

      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(MenuItemButton, 'Photos'), findsOneWidget);
      expect(find.widgetWithText(MenuItemButton, 'Files'), findsOneWidget);
      expect(find.widgetWithText(MenuItemButton, 'Folder'), findsNothing);
      expect(photos, 0, reason: 'opening the chooser must not start an upload');
      expect(files, 0);

      await tester.tap(find.widgetWithText(MenuItemButton, 'Photos'));
      await tester.pumpAndSettle();
      expect(photos, 1);
      expect(files, 0);
    });

    testWidgets('Photos sits above Files when folders are also offered', (
      tester,
    ) async {
      await pumpBar(
        tester,
        onUpload: () {},
        onUploadPhotos: () {},
        onUploadFolder: () {},
      );

      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(MenuItemButton, 'Photos'), findsOneWidget);
      expect(find.widgetWithText(MenuItemButton, 'Files'), findsOneWidget);
      expect(find.widgetWithText(MenuItemButton, 'Folder'), findsOneWidget);

      final photosY = tester
          .getTopLeft(find.widgetWithText(MenuItemButton, 'Photos'))
          .dy;
      final filesY = tester
          .getTopLeft(find.widgetWithText(MenuItemButton, 'Files'))
          .dy;
      final folderY = tester
          .getTopLeft(find.widgetWithText(MenuItemButton, 'Folder'))
          .dy;
      expect(photosY, lessThan(filesY));
      expect(filesY, lessThan(folderY));
    });

    // #6090: an upload of 1,678 files must not hold the Upload button until
    // the last one lands. The chip keeps the combined count and its menu keeps
    // the sources, so a pick joins the running queue.
    testWidgets('an upload in flight shows the combined count and still '
        'offers every source', (tester) async {
      var files = 0;
      var photos = 0;
      var folders = 0;
      await pumpBar(
        tester,
        onUpload: () => files++,
        onUploadPhotos: () => photos++,
        onUploadFolder: () => folders++,
        onCancelUpload: () {},
        onShowProgress: () {},
        isUploading: true,
        uploadTotal: 1678,
        uploadCompleted: 1676,
      );

      expect(find.text('Upload'), findsNothing);
      expect(find.text('1676/1678'), findsOneWidget);

      for (final item in ['Photos', 'Files', 'Folder']) {
        await tester.tap(find.text('1676/1678'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(MenuItemButton, item));
        await tester.pumpAndSettle();
      }

      expect([photos, files, folders], [1, 1, 1]);
    });

    testWidgets('while uploading the sources sit above Show progress and '
        'Cancel upload', (tester) async {
      await pumpBar(
        tester,
        onUpload: () {},
        onUploadPhotos: () {},
        onUploadFolder: () {},
        onCancelUpload: () {},
        onShowProgress: () {},
        isUploading: true,
        uploadTotal: 100,
        uploadCompleted: 12,
      );

      await tester.tap(find.text('12/100'));
      await tester.pumpAndSettle();

      double top(String label) =>
          tester.getTopLeft(find.widgetWithText(MenuItemButton, label)).dy;
      expect(top('Photos'), lessThan(top('Files')));
      expect(top('Files'), lessThan(top('Folder')));
      expect(top('Folder'), lessThan(top('Show progress')));
      expect(top('Show progress'), lessThan(top('Cancel upload')));
      expect(find.byType(Divider), findsOneWidget);
    });

    testWidgets('while uploading with one source the chip is still a menu '
        'that adds files', (tester) async {
      // Android / desktop-without-folder: idle, the chip uploads straight
      // away; mid-run it has Show progress and Cancel to offer too, so Files
      // goes in the menu with them.
      var files = 0;
      await pumpBar(
        tester,
        onUpload: () => files++,
        onCancelUpload: () {},
        isUploading: true,
        uploadTotal: 3,
        uploadCompleted: 1,
      );

      expect(
        tester.widget(find.byKey(const ValueKey('file_top_bar_upload'))),
        isA<QuarkBarChip>(),
      );
      await tester.tap(find.text('1/3'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(MenuItemButton, 'Cancel upload'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(MenuItemButton, 'Files'));
      await tester.pumpAndSettle();

      expect(files, 1);
    });

    testWidgets('an upload in flight can still be cancelled', (tester) async {
      // A batch failing its way through a large folder must not leave the user
      // watching a disabled button with no way out.
      var cancels = 0;
      var files = 0;
      await pumpBar(
        tester,
        onUpload: () => files++,
        onUploadPhotos: () {},
        onUploadFolder: () {},
        onCancelUpload: () => cancels++,
        isUploading: true,
        uploadTotal: 100,
        uploadCompleted: 12,
      );

      await tester.tap(find.text('12/100'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, 'Cancel upload'));
      await tester.pumpAndSettle();

      expect(cancels, 1);
      expect(files, 0);
    });

    // #3972: "12/100" says nothing about a 2 GB file in flight. The chip
    // leads to where each file's bytes, rate and time left are shown.
    testWidgets('while uploading, the chip offers to show the progress', (
      tester,
    ) async {
      var shown = 0;
      await pumpBar(
        tester,
        onUpload: () {},
        onCancelUpload: () {},
        onShowProgress: () => shown++,
        isUploading: true,
        uploadTotal: 10,
        uploadCompleted: 0,
      );

      await tester.tap(find.text('0/10'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('file_top_bar_upload_progress')),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(MenuItemButton, 'Show progress'));
      await tester.pumpAndSettle();
      expect(shown, 1);
    });

    testWidgets('with no cancel handler the menu offers only the sources', (
      tester,
    ) async {
      await pumpBar(
        tester,
        onUpload: () {},
        onUploadFolder: () {},
        isUploading: true,
        uploadTotal: 100,
        uploadCompleted: 12,
      );

      await tester.tap(find.text('12/100'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(MenuItemButton, 'Files'), findsOneWidget);
      expect(find.widgetWithText(MenuItemButton, 'Folder'), findsOneWidget);
      expect(
        find.widgetWithText(MenuItemButton, 'Cancel upload'),
        findsNothing,
      );
      expect(find.byType(Divider), findsNothing);
    });

    // #3194, #4105: with several sources the chip opens one menu. Its sources
    // upload to the default device, and its Choose device submenu holds the same
    // sources, each asking for the device. With one source the chip uploads and
    // its ▾ segment asks for the device.
    group('choosing a device', () {
      const choose = ValueKey('file_top_bar_upload_choose');
      const upload = ValueKey('file_top_bar_upload');
      const progress = ValueKey('file_top_bar_upload_progress');
      late List<String> calls;
      setUp(() => calls = []);

      DeviceWriteCallback record(String source) =>
          ({chooseDevice = false}) =>
              calls.add('$source${chooseDevice ? ' choosing' : ''}');

      Future<void> pumpChip(
        WidgetTester tester, {
        bool sources = true,
        bool canChooseDevice = true,
        bool isUploading = false,
        Size size = const Size(1400, 900),
      }) => pumpApp(
        tester,
        Center(
          child: FileTopBarUploadChip(
            isUploading: isUploading,
            uploadTotal: isUploading ? 1678 : 0,
            uploadCompleted: isUploading ? 1676 : 0,
            onUploadPressed: record('files'),
            onUploadPhotosPressed: sources ? record('photos') : null,
            onUploadFolderPressed: sources ? record('folder') : null,
            onCancelUploadPressed: () => calls.add('cancel'),
            onShowUploadProgressPressed: () => calls.add('progress'),
            canChooseDevice: canChooseDevice,
          ),
        ),
        size: size,
        brightness: Brightness.light,
        scaffold: true,
      );

      Future<void> tapAndSettle(WidgetTester tester, Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      testWidgets('one menu: its sources upload to the default device, and the '
          'Choose device submenu holds the same sources asking for the '
          'device', (tester) async {
        await pumpChip(tester);

        // One control, one menu: no ▾ segment beside the chip.
        expect(find.byType(QuarkBarSplitChip), findsNothing);

        for (final item in ['Photos', 'Files', 'Folder']) {
          await tapAndSettle(tester, find.text('Upload'));
          expect(find.byKey(choose), findsOneWidget);
          await tapAndSettle(tester, find.widgetWithText(MenuItemButton, item));

          await tapAndSettle(tester, find.text('Upload'));
          await tapAndSettle(tester, find.byKey(choose));
          // The submenu repeats the sources below the top-level ones.
          expect(find.widgetWithText(MenuItemButton, item), findsNWidgets(2));
          await tapAndSettle(
            tester,
            find.widgetWithText(MenuItemButton, item).last,
          );
        }

        expect(calls, [
          'photos',
          'photos choosing',
          'files',
          'files choosing',
          'folder',
          'folder choosing',
        ]);
      });

      testWidgets('with one device the menu has no Choose device submenu', (
        tester,
      ) async {
        await pumpChip(tester, canChooseDevice: false);

        await tapAndSettle(tester, find.text('Upload'));

        expect(find.widgetWithText(MenuItemButton, 'Files'), findsOneWidget);
        expect(find.byKey(choose), findsNothing);
      });

      testWidgets('with one source the ▾ segment uploads, asking for the '
          'device', (tester) async {
        await pumpChip(tester, sources: false);

        await tester.tap(find.byKey(choose));
        await tester.pumpAndSettle();

        expect(calls, ['files choosing']);
      });

      // #6090: mid-run the menu is the idle one with the run's controls below
      // it, at a phone's width as on a desktop.
      for (final (name, size) in [
        ('narrow', narrowViewport),
        ('wide', wideViewport),
      ]) {
        testWidgets('while uploading ($name) the sources and Choose device sit '
            'above Show progress and Cancel upload', (tester) async {
          await pumpChip(tester, isUploading: true, size: size);

          // On a phone the count moves into the chip's tooltip with the rest
          // of the bar's words; it is still the combined count.
          expect(
            tester.widget<QuarkBarChip>(find.byKey(upload)).label,
            '1676/1678',
          );
          await tapAndSettle(tester, find.byKey(upload));
          expect(find.byKey(choose), findsOneWidget);
          expect(find.byKey(progress), findsOneWidget);
          expect(
            tester.getTopLeft(find.byKey(choose)).dy,
            lessThan(tester.getTopLeft(find.byKey(progress)).dy),
          );
          await expectTapTargetGuidelines(tester);

          await tapAndSettle(tester, find.byKey(choose));
          await tapAndSettle(
            tester,
            find.widgetWithText(MenuItemButton, 'Folder').last,
          );
          await tapAndSettle(tester, find.byKey(upload));
          await tapAndSettle(
            tester,
            find.widgetWithText(MenuItemButton, 'Photos'),
          );
          await tapAndSettle(tester, find.byKey(upload));
          await tapAndSettle(tester, find.byKey(progress));

          expect(calls, ['folder choosing', 'photos', 'progress']);
        });

        testWidgets('while uploading ($name) with one device there is no '
            'Choose device', (tester) async {
          await pumpChip(
            tester,
            isUploading: true,
            canChooseDevice: false,
            size: size,
          );

          await tapAndSettle(tester, find.byKey(upload));
          expect(find.byKey(choose), findsNothing);
          expect(find.widgetWithText(MenuItemButton, 'Files'), findsOneWidget);
          expect(find.byKey(progress), findsOneWidget);
          await expectTapTargetGuidelines(tester);

          await tapAndSettle(
            tester,
            find.widgetWithText(MenuItemButton, 'Files'),
          );
          expect(calls, ['files']);
        });
      }

      testWidgets('with one source and one device there is no ▾ segment', (
        tester,
      ) async {
        await pumpChip(tester, sources: false, canChooseDevice: false);

        expect(find.byKey(choose), findsNothing);
      });
    });
  });
}
