import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/version_retention_controller.dart';
import 'package:quark/models/version_retention.dart';
import 'package:quark/widgets/file_versions/folder_versions_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A folder's version settings sheet (#4713): it loads on open, says what a
/// change removes, and asks before saving one that removes versions.
void main() {
  const kept = VersionPolicy(maxVersions: 50, maxAgeDays: 90);

  Future<List<VersionPolicy>> pumpSheet(
    WidgetTester tester, {
    VersionUsage removes = const VersionUsage(
      files: 3,
      versions: 34,
      bytes: 9 * 1024 * 1024,
    ),
  }) async {
    final saved = <VersionPolicy>[];
    var stored = kept;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FolderVersionsSheet(
              relPath: 'Docs',
              controller: VersionRetentionController(
                path: 'Docs',
                loadRetention: (_) async => VersionRetention(
                  policy: stored,
                  defaults: kept,
                  usage: const VersionUsage(
                    files: 6,
                    versions: 48,
                    bytes: 12 * 1024 * 1024,
                  ),
                ),
                previewRetention: (_, _) async => removes,
                setRetention: (_, policy) async {
                  saved.add(policy);
                  stored = policy;
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return saved;
  }

  Future<void> pick(WidgetTester tester, String key, String label) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  final save = find.byKey(const ValueKey('version_retention_save'));

  testWidgets('loads what the folder keeps and what its versions use', (
    tester,
  ) async {
    await pumpSheet(tester);

    expect(
      find.text(
        'Versions of files in this folder use 12.0 MB: 48 versions of 6 files.',
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('version_retention_impact')),
      findsNothing,
    );
  });

  testWidgets('says what a change removes and asks before removing it', (
    tester,
  ) async {
    final saved = await pumpSheet(tester);
    await pick(
      tester,
      'version_retention_max_versions',
      '5 automatic versions per file',
    );

    const sentence =
        'Saving removes 34 versions from 3 files and frees 9.0 MB. This '
        'cannot be undone.';
    expect(find.text(sentence), findsOneWidget);
    expect(find.text('Remove 34 versions and save'), findsOneWidget);

    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Remove 34 versions?'), findsOneWidget);
    expect(find.text(sentence), findsNWidgets(2));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty, reason: 'canceling saves nothing');

    await tester.tap(save);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(saved, [const VersionPolicy(maxVersions: 5, maxAgeDays: 90)]);
    expect(find.text(FolderVersionsSheet.savedRemoving), findsOneWidget);
  });

  testWidgets('a change that removes nothing saves without asking', (
    tester,
  ) async {
    final saved = await pumpSheet(
      tester,
      removes: const VersionUsage(files: 0, versions: 0, bytes: 0),
    );
    await pick(tester, 'version_retention_max_age', '1 year');

    expect(find.text('Saving removes nothing now.'), findsOneWidget);
    expect(find.byType(QuarkDangerButton), findsNothing);
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved, [const VersionPolicy(maxVersions: 50, maxAgeDays: 365)]);
    expect(find.text(FolderVersionsSheet.saved), findsOneWidget);
  });
}
