import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The settings for backing up folders from a computer (#5574).
void main() {
  Finder key(String name) => find.byKey(ValueKey('computer_backup_$name'));

  const folders = [
    ComputerBackupFolderItem(
      id: 'docs',
      name: 'Documents',
      path: '/home/ada/Documents',
    ),
    ComputerBackupFolderItem(
      id: 'usb',
      name: 'Photos',
      path:
          '/media/ada/A drive with quite a long name/and a folder in it with '
          'a longer one/Photos',
      note: "This folder can't be found.",
    ),
    ComputerBackupFolderItem(
      id: 'shut',
      name: 'Downloads',
      path: '/Users/ada/Downloads',
      note: "Quark isn't allowed to open this folder.",
      canChooseAgain: true,
    ),
  ];
  const question = ComputerBackupQuestion(
    message: '12,400 files, 38 GB. Your Quark has 410 GB free.',
    acceptLabel: 'Start copying',
    declineLabel: 'Not now',
  );

  Future<List<String>> pump(
    WidgetTester tester, {
    Size size = wideViewport,
    bool enabled = true,
    List<ComputerBackupFolderItem> items = folders,
    String? deviceName = 'Built-in storage',
    String status = '',
    bool isBusy = false,
    double? progress,
    ComputerBackupQuestion? question,
    List<String> skipped = const [],
    bool showSkipped = false,
    bool? keepsRunning,
    String? error,
  }) async {
    final events = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ComputerBackupPanel(
          enabled: enabled,
          onEnabledChanged: (on) => events.add('enabled $on'),
          folders: items,
          onRemoveFolder: (id) => events.add('remove $id'),
          onChooseFolderAgain: (id) => events.add('again $id'),
          shortcuts: const {'downloads': 'Downloads', 'documents': 'Documents'},
          onAddFolder: (id) => events.add('add $id'),
          computerName: 'Ada-Laptop',
          onRename: () => events.add('rename'),
          deviceName: deviceName,
          onChooseDevice: () => events.add('device'),
          status: status,
          isBusy: isBusy,
          progress: progress,
          question: question,
          onAnswer: (yes) => events.add('answer $yes'),
          onBackUpNow: () => events.add('now'),
          onStop: () => events.add('stop'),
          skipped: skipped,
          onShowSkipped: showSkipped ? () => events.add('skipped') : null,
          keepsRunning: keepsRunning,
          onKeepsRunningChanged: (on) => events.add('keep running $on'),
          onQuit: () => events.add('quit'),
          error: error,
        ),
      ),
      size: size,
    );
    return events;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pump();
  }

  testBothViewports('lays out everything it can show', (tester, size) async {
    await pump(
      tester,
      size: size,
      status: "Backed up 1,199 of 1,200 files. 1 file couldn't be copied.",
      skipped: const ['3 folders of files that apps can make again skipped.'],
      showSkipped: true,
      question: question,
      keepsRunning: true,
      error: 'That folder is already being backed up.',
    );
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('offers to choose a folder that is shut again', (tester) async {
    final events = await pump(tester);

    expect(find.text('Choose this folder again'), findsOneWidget);
    await tester.tap(key('choose_again_shut'));
    expect(events, ['again shut']);
  });

  testWidgets('off, shows what it does and the switch alone', (tester) async {
    final events = await pump(tester, enabled: false);

    expect(find.textContaining("doesn't delete it there"), findsOneWidget);
    expect(find.textContaining('An admin of your Quark'), findsOneWidget);
    expect(key('add'), findsNothing);
    expect(key('now'), findsNothing);

    await tap(
      tester,
      find.descendant(of: key('enabled'), matching: find.byType(Switch)),
    );
    expect(events, ['enabled true']);
  });

  testWidgets('lists each folder with its trouble', (tester) async {
    await pump(tester);

    expect(key('folder_docs'), findsOneWidget);
    expect(find.text('/home/ada/Documents'), findsOneWidget);
    expect(find.text("This folder can't be found."), findsOneWidget);
    expect(find.textContaining('No folders yet'), findsNothing);
  });

  testWidgets('every button reports once', (tester) async {
    final events = await pump(tester, showSkipped: true);
    for (final name in [
      'remove_usb',
      'add',
      'shortcut_downloads',
      'name',
      'device',
      'show_skipped',
      'now',
    ]) {
      await tap(tester, key(name));
    }

    expect(events, [
      'remove usb',
      'add null',
      'add downloads',
      'rename',
      'device',
      'skipped',
      'now',
    ]);
  });

  testWidgets('offers to go on with the window closed', (tester) async {
    await pump(tester);
    expect(key('keep_running'), findsNothing);
    expect(key('quit'), findsNothing);
    expect(key('only_open'), findsOneWidget);

    final events = await pump(tester, keepsRunning: false);
    expect(key('only_open'), findsNothing);
    expect(key('quit'), findsNothing);
    final toggle = find.descendant(
      of: key('keep_running'),
      matching: find.byType(Switch),
    );
    await tap(tester, toggle);
    expect(events, ['keep running true']);
  });

  testWidgets('while it goes on, says so and can be quit', (tester) async {
    final events = await pump(tester, keepsRunning: true);
    expect(
      find.textContaining('keeps running when you close its window'),
      findsOneWidget,
    );
    await tap(tester, key('quit'));
    expect(events, ['quit']);
  });

  testWidgets('with no folder there is nothing to back up yet', (tester) async {
    final events = await pump(tester, items: const []);

    expect(find.textContaining('No folders yet'), findsOneWidget);
    await tap(tester, key('now'));
    expect(events, isEmpty);
  });

  testWidgets('leaves the device out for an account with no choice', (
    tester,
  ) async {
    await pump(tester, deviceName: null);
    expect(key('device'), findsNothing);
  });

  testWidgets('counting shows a loader, copying a bar, both with Stop', (
    tester,
  ) async {
    await pump(tester, isBusy: true, status: 'Looking through your folders…');
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(key('now'), findsNothing);

    final events = await pump(
      tester,
      isBusy: true,
      progress: 0.25,
      status: 'Backing up. 1 of 4 files done.',
      skipped: const ['1 empty file skipped.'],
      showSkipped: true,
    );
    expect(find.byType(QuarkLoader), findsNothing);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.25,
    );
    expect(find.text('1 empty file skipped.'), findsNothing);
    expect(key('show_skipped'), findsNothing);
    await tap(tester, key('stop'));
    expect(events, ['stop']);
  });

  testWidgets('a question takes the place of Back up now', (tester) async {
    final events = await pump(tester, question: question);

    expect(find.text(question.message), findsOneWidget);
    expect(key('now'), findsNothing);
    await tap(tester, key('accept'));
    await tap(tester, key('decline'));
    expect(events, ['answer true', 'answer false']);
  });

  testBothViewports('the summary card says how the backup stands', (
    tester,
    size,
  ) async {
    const summary = BackupStatusDeviceItem(
      id: 'this_computer',
      name: 'Ada-Laptop',
      isThisDevice: true,
      headline: "2 couldn't be backed up",
      tone: BackupStatusTone.error,
      canRetryAll: true,
    );
    final events = <String>[];
    Future<void> show({bool isBusy = false}) => pumpAt(
      tester,
      SingleChildScrollView(
        child: ComputerBackupPanel(
          enabled: true,
          computerName: 'Ada-Laptop',
          summary: summary,
          isBusy: isBusy,
          onRetryAll: () => events.add('retry'),
          onShowDeleted: () => events.add('deleted'),
        ),
      ),
      size: size,
    );
    await show();
    expect(find.text(summary.headline), findsOneWidget);
    await tap(
      tester,
      find.byKey(const ValueKey('backup_status_retry_this_computer')),
    );
    await tap(tester, key('show_deleted'));
    expect(events, ['retry', 'deleted']);
    expect(tester.takeException(), isNull);

    await show(isBusy: true);
    expect(find.text(summary.headline), findsNothing);
    expect(key('show_deleted'), findsNothing);
  });
}
