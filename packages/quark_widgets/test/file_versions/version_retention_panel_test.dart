import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The folder retention panel: its loading state, the usage and removal
/// sentences, the choices and their callbacks, and a Save that turns
/// destructive, and says so, only when saving removes versions.
void main() {
  const usage = VersionRetentionUsage(
    files: 6,
    versions: 48,
    sizeLabel: '12 MB',
  );

  Future<void> pumpPanel(
    WidgetTester tester, {
    Size size = wideViewport,
    int maxVersions = 50,
    int maxAgeDays = 90,
    VersionRetentionUsage? removes,
    bool isLoading = false,
    bool isPreviewing = false,
    bool canSave = false,
    String? error,
    ValueChanged<int>? onMaxVersionsChanged,
    ValueChanged<int>? onMaxAgeDaysChanged,
    VoidCallback? onSave,
  }) => pumpInSheet(
    tester,
    VersionRetentionPanel(
      maxVersions: maxVersions,
      maxAgeDays: maxAgeDays,
      defaultMaxVersions: 50,
      defaultMaxAgeDays: 90,
      usage: usage,
      removes: removes,
      isLoading: isLoading,
      isPreviewing: isPreviewing,
      canSave: canSave,
      error: error,
      onMaxVersionsChanged: onMaxVersionsChanged,
      onMaxAgeDaysChanged: onMaxAgeDaysChanged,
      onSave: onSave,
    ),
    size: size,
  );

  Finder save() => find.byKey(const ValueKey('version_retention_save'));

  testBothViewports('shows a loader in place of the choices while loading', (
    tester,
    size,
  ) async {
    await pumpPanel(tester, size: size, isLoading: true);

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(
      find.byKey(const ValueKey('version_retention_max_versions')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('says what the versions use and what is kept', (
    tester,
    size,
  ) async {
    await pumpPanel(tester, size: size, error: "Couldn't save.");

    expect(
      find.text(
        'Versions of files in this folder use 12 MB: 48 versions of 6 files.',
      ),
      findsOneWidget,
    );
    expect(
      find.text('50 automatic versions per file (default)'),
      findsOneWidget,
    );
    expect(find.text('90 days (default)'), findsOneWidget);
    expect(find.text("Couldn't save."), findsOneWidget);
    expect(
      find.byKey(const ValueKey('version_retention_impact')),
      findsNothing,
      reason: 'unchanged choices remove nothing, so there is nothing to say',
    );
    expect(tester.widget<FilledButton>(save()).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'says plainly what saving removes and names the button for it',
    (tester, size) async {
      var saved = 0;
      await pumpPanel(
        tester,
        size: size,
        maxVersions: 5,
        canSave: true,
        removes: const VersionRetentionUsage(
          files: 3,
          versions: 34,
          sizeLabel: '9.1 MB',
          deletedFiles: 1,
        ),
        onSave: () => saved++,
      );

      expect(
        find.text(
          'Saving removes 34 versions from 3 files and frees 9.1 MB. That '
          'includes every version of 1 file deleted for good. This cannot be '
          'undone.',
        ),
        findsOneWidget,
      );
      expect(find.byType(QuarkDangerButton), findsOneWidget);
      expect(find.text('Remove 34 versions and save'), findsOneWidget);
      await tester.ensureVisible(save());
      await tester.tap(save());
      expect(saved, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a change that removes nothing is a plain Save', (tester) async {
    var saved = 0;
    await pumpPanel(
      tester,
      maxVersions: 100,
      canSave: true,
      removes: const VersionRetentionUsage(
        files: 0,
        versions: 0,
        sizeLabel: '0 B',
      ),
      onSave: () => saved++,
    );

    expect(find.text('Saving removes nothing now.'), findsOneWidget);
    expect(find.byType(QuarkDangerButton), findsNothing);
    await tester.tap(save());
    expect(saved, 1);
  });

  testWidgets('dims Save while it works out what a change removes', (
    tester,
  ) async {
    await pumpPanel(
      tester,
      maxVersions: 5,
      canSave: true,
      isPreviewing: true,
      onSave: () {},
    );

    expect(find.text('Checking what this removes…'), findsOneWidget);
    expect(tester.widget<FilledButton>(save()).onPressed, isNull);
  });

  testWidgets('reports the count and the days picked', (tester) async {
    final picked = <int>[];
    await pumpPanel(
      tester,
      onMaxVersionsChanged: picked.add,
      onMaxAgeDaysChanged: picked.add,
    );

    await tester.tap(
      find.byKey(const ValueKey('version_retention_max_versions')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('10 automatic versions per file').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('version_retention_max_age')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 year').last);
    await tester.pumpAndSettle();

    expect(picked, [10, 365]);
  });

  test('counts read as words', () {
    expect(VersionRetentionPanel.days(1), '1 day');
    expect(VersionRetentionPanel.days(730), '2 years');
    expect(VersionRetentionPanel.count(1, 'file'), '1 file');
    expect(
      VersionRetentionPanel.usageSentence(
        const VersionRetentionUsage(files: 0, versions: 0, sizeLabel: '0 B'),
      ),
      'No file in this folder has saved versions yet.',
    );
  });
}
