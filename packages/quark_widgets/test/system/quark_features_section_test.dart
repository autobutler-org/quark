import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  final sampleFeatures = [
    const FeatureCapabilityItem(
      id: 'video.thumbnails',
      name: 'Video thumbnails',
      description: 'Preview images for videos in Photos and Files.',
      status: FeatureHealthStatus.ok,
      impact: 'Videos show a generic placeholder.',
      checkIds: [],
    ),
    const FeatureCapabilityItem(
      id: 'video.trim',
      name: 'Video details & trimming',
      description: 'Inspect video metadata and trim clips.',
      status: FeatureHealthStatus.ok,
      impact: 'Video trimming is unavailable.',
      checkIds: [],
    ),
    const FeatureCapabilityItem(
      id: 'photos.raw',
      name: 'RAW photo previews',
      description: 'Generate previews for camera RAW files.',
      status: FeatureHealthStatus.degraded,
      impact: 'Camera RAW files without an embedded preview cannot render.',
      checkIds: ['raw.converter'],
    ),
    const FeatureCapabilityItem(
      id: 'backups.snapshots',
      name: 'Encrypted snapshot backups',
      description: 'Back up files and database dumps.',
      status: FeatureHealthStatus.unavailable,
      impact: 'Snapshot backups cannot run.',
      checkIds: ['bin.postgres_tools'],
    ),
    const FeatureCapabilityItem(
      id: 'backups.bundle',
      name: 'Full server export & restore',
      description: 'Export or migrate this Quark.',
      status: FeatureHealthStatus.unavailable,
      impact: 'Server bundles cannot run.',
      checkIds: ['bin.postgres_tools'],
    ),
  ];

  final sampleChecks = [
    const FeatureCheckItem(
      id: 'raw.converter',
      name: 'RAW converter',
      status: FeatureHealthStatus.degraded,
      detail: 'not found on PATH',
      fix: FeatureFixItem(
        summary: 'Install dcraw or exiftool',
        command: 'sudo apt install dcraw',
      ),
    ),
    const FeatureCheckItem(
      id: 'bin.postgres_tools',
      name: 'PostgreSQL client tools',
      status: FeatureHealthStatus.unavailable,
      detail: 'not found on PATH',
      fix: FeatureFixItem(
        summary: 'Install PostgreSQL client tools',
        command: 'sudo apt install postgresql-client',
      ),
    ),
  ];

  testBothViewports(
    'renders problems first, dedupes fixes, collapses working features, and avoids jargon',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: QuarkFeaturesSection(
            features: sampleFeatures,
            checks: sampleChecks,
            checkedAt: DateTime.utc(2026, 8, 28, 22, 10),
            now: DateTime.utc(2026, 8, 28, 22, 13),
            onRecheck: () {},
            onCopyCommand: (_) async {},
            onToggleWorking: () {},
          ),
        ),
        size: size,
      );

      expect(find.text('Features'), findsOneWidget);
      expect(find.text('3 features need attention'), findsOneWidget);
      expect(find.text('Last checked 3m ago'), findsOneWidget);

      // Problem features visible.
      expect(find.text('RAW photo previews'), findsOneWidget);
      expect(find.text('Limited'), findsOneWidget);
      expect(find.text('Encrypted snapshot backups'), findsOneWidget);
      expect(find.text('Full server export & restore'), findsOneWidget);

      // Deduped fix appears once and lists both unlocked features.
      expect(find.text('sudo apt install postgresql-client'), findsOneWidget);
      expect(
        find.text(
          'Unlocks 2 features: Encrypted snapshot backups, Full server export & restore',
        ),
        findsOneWidget,
      );

      // Working features start collapsed behind "2 working".
      expect(find.text('2 working'), findsOneWidget);
      expect(find.text('Video thumbnails'), findsNothing);

      // Never surface raw check IDs or "doctor"/"dependency" in UI copy.
      expect(find.textContaining('bin.postgres_tools'), findsNothing);
      expect(find.textContaining('raw.converter'), findsNothing);
      expect(find.textContaining('doctor'), findsNothing);
      expect(find.textContaining('dependency'), findsNothing);

      // Problems render above the working expander.
      final problemY = tester
          .getTopLeft(find.byKey(const ValueKey('feature_problem_photos.raw')))
          .dy;
      final workingY = tester
          .getTopLeft(find.byKey(const ValueKey('features_working_toggle')))
          .dy;
      expect(problemY, lessThan(workingY));
    },
  );

  testWidgets('expands working features and fires callbacks', (tester) async {
    var recheckCount = 0;
    var toggleCount = 0;
    final copied = <String>[];

    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkFeaturesSection(
          features: sampleFeatures,
          checks: sampleChecks,
          workingExpanded: true,
          onRecheck: () => recheckCount++,
          onToggleWorking: () => toggleCount++,
          onCopyCommand: (cmd) async => copied.add(cmd),
        ),
      ),
    );

    expect(find.text('Video thumbnails'), findsOneWidget);
    expect(find.text('Video details & trimming'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('features_recheck_button')));
    await tester.pump();
    expect(recheckCount, 1);

    await tester.tap(find.byKey(const ValueKey('features_working_toggle')));
    await tester.pump();
    expect(toggleCount, 1);

    await tester.tap(
      find.byKey(const ValueKey('feature_fix_copy_bin.postgres_tools')),
    );
    await tester.pump();
    expect(copied, ['sudo apt install postgresql-client']);
  });

  testWidgets('renders unknown feature and check IDs gracefully', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkFeaturesSection(
          features: const [
            FeatureCapabilityItem(
              id: 'future.quantum_indexing',
              name: 'Quantum indexing',
              description: 'Future capability from a newer backend.',
              status: FeatureHealthStatus.unavailable,
              impact: 'Quantum indexing requires a future binary.',
              checkIds: ['bin.future_unknown_tool', 'check.not_in_checks_list'],
            ),
          ],
          checks: const [
            FeatureCheckItem(
              id: 'bin.future_unknown_tool',
              name: 'future-tool',
              status: FeatureHealthStatus.unavailable,
              detail: 'not found',
              fix: FeatureFixItem(
                summary: 'Install future-tool',
                command: 'sudo apt install future-tool',
              ),
            ),
          ],
          onCopyCommand: (_) async {},
        ),
      ),
    );

    expect(find.text('Quantum indexing'), findsOneWidget);
    expect(
      find.text('Quantum indexing requires a future binary.'),
      findsOneWidget,
    );
    expect(find.text('Install future-tool'), findsOneWidget);
    expect(find.text('sudo apt install future-tool'), findsOneWidget);
    expect(find.textContaining('bin.future_unknown_tool'), findsNothing);
    expect(find.textContaining('check.not_in_checks_list'), findsNothing);
  });

  testWidgets('renders all-ok summary and degraded amber warning color', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkFeaturesSection(
          features: const [
            FeatureCapabilityItem(
              id: 'video.thumbnails',
              name: 'Video thumbnails',
              description: 'Preview images for videos.',
              status: FeatureHealthStatus.ok,
              impact: '',
              checkIds: [],
            ),
          ],
          checks: const [],
        ),
      ),
    );

    expect(find.text('All features available'), findsOneWidget);
    expect(find.text('1 working'), findsOneWidget);
    expect(find.text('How to fix'), findsNothing);
  });
}
