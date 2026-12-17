import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The version history panel: its loading, empty, error and list states, the
/// Preview and Restore callbacks, and the busy state that keeps two restores
/// from overlapping.
void main() {
  final versions = [
    FileVersionItem(
      id: 'v3',
      createdAt: DateTime(2026, 10, 11, 15, 4),
      sizeLabel: '2.0 KB',
      author: 'You',
      label: 'Before restore',
    ),
    FileVersionItem(
      id: 'v2',
      createdAt: DateTime(2026, 10, 10, 9, 30),
      sizeLabel: '1.5 KB',
      author: 'alice',
      label: 'Final draft',
      isNamed: true,
    ),
    FileVersionItem(
      id: 'v1',
      createdAt: DateTime(2026, 10, 9, 8),
      sizeLabel: '900 B',
    ),
  ];

  Future<void> pumpPanel(
    WidgetTester tester, {
    Size size = wideViewport,
    Brightness brightness = Brightness.dark,
    List<FileVersionItem>? items,
    bool isLoading = false,
    String? error,
    String? notice,
    String? busyId,
    Set<String>? compareSelectedIds,
    ValueChanged<String>? onPreview,
    ValueChanged<String>? onRestore,
    ValueChanged<String>? onCompare,
    VoidCallback? onToggleCompareMode,
    ValueChanged<String>? onToggleCompareVersion,
    VoidCallback? onCompareSelected,
    ValueChanged<String>? onDelete,
    VoidCallback? onSaveNamed,
    VoidCallback? onRefresh,
  }) => pumpInSheet(
    tester,
    FileVersionsPanel(
      versions: items ?? versions,
      isLoading: isLoading,
      error: error,
      notice: notice,
      busyId: busyId,
      compareSelectedIds: compareSelectedIds,
      onPreview: onPreview,
      onRestore: onRestore,
      onCompare: onCompare,
      onToggleCompareMode: onToggleCompareMode,
      onToggleCompareVersion: onToggleCompareVersion,
      onCompareSelected: onCompareSelected,
      onDelete: onDelete,
      onSaveNamed: onSaveNamed,
      onRefresh: onRefresh,
    ),
    size: size,
    brightness: brightness,
  );

  IconButton button(WidgetTester tester, String key) =>
      tester.widget<IconButton>(find.byKey(ValueKey(key)));

  // Loading, empty and failed: one state each, never two at once. A failed
  // load is not an empty history.
  for (final (state, isLoading, error, loader, empty) in [
    ('shows a loader while the first load is out', true, null, true, false),
    ('says so when the file has no versions', false, null, false, true),
    (
      'renders the error the caller handed it',
      false,
      "Couldn't load the versions.",
      false,
      false,
    ),
  ]) {
    testBothViewports(state, (tester, size) async {
      await pumpPanel(
        tester,
        size: size,
        items: const [],
        isLoading: isLoading,
        error: error,
      );

      expect(find.byKey(const ValueKey('file_versions_panel')), findsOneWidget);
      expect(find.byType(QuarkLoader), loader ? findsOneWidget : findsNothing);
      expect(
        find.textContaining('No earlier versions'),
        empty ? findsOneWidget : findsNothing,
      );
      if (error != null) expect(find.text(error), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testBothViewports('lists each version with its time, size and author', (
    tester,
    size,
  ) async {
    await pumpPanel(tester, size: size, onPreview: (_) {}, onRestore: (_) {});

    for (final version in versions) {
      expect(
        find.byKey(ValueKey('file_version_tile_${version.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('file_version_preview_${version.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('file_version_restore_${version.id}')),
        findsOneWidget,
      );
    }
    expect(find.text('Oct 11, 2026, 3:04 PM'), findsOneWidget);
    expect(find.text('Before restore · 2.0 KB · You'), findsOneWidget);
    expect(find.text('Final draft · 1.5 KB · alice'), findsOneWidget);
    expect(
      find.text('Automatic · 900 B'),
      findsOneWidget,
      reason: 'an author nobody could name is left out, not half-labeled',
    );
    expect(find.byType(QuarkLoader), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('says how much space the versions take', (
    tester,
    size,
  ) async {
    await pumpInSheet(
      tester,
      FileVersionsPanel(versions: versions, usageLabel: '4.4 KB'),
      size: size,
    );
    expect(find.text('These versions use 4.4 KB.'), findsOneWidget);

    await pumpInSheet(
      tester,
      const FileVersionsPanel(versions: [], usageLabel: '0 B'),
      size: size,
    );
    expect(
      find.byKey(const ValueKey('file_versions_usage')),
      findsNothing,
      reason: 'a file with no versions has no space to report',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps the rows on screen through a refresh', (tester) async {
    await pumpPanel(tester, isLoading: true, error: 'Offline.');

    expect(find.byKey(const ValueKey('file_version_tile_v2')), findsOneWidget);
    expect(find.text('Offline.'), findsOneWidget);
  });

  testWidgets('reports the version whose button was tapped', (tester) async {
    final events = <String>[];
    await pumpPanel(
      tester,
      onPreview: (id) => events.add('preview $id'),
      onRestore: (id) => events.add('restore $id'),
      onRefresh: () => events.add('refresh'),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v2')));
    await tester.tap(find.byKey(const ValueKey('file_version_restore_v1')));
    await tester.tap(find.byKey(const ValueKey('refresh_button')));
    await tester.pump();

    expect(events, ['preview v2', 'restore v1', 'refresh']);
  });

  testWidgets('shows the busy row loading and dims the others', (tester) async {
    final events = <String>[];
    await pumpPanel(
      tester,
      busyId: 'v2',
      onPreview: events.add,
      onRestore: events.add,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('file_version_restore_v2')), findsNothing);
    expect(button(tester, 'file_version_restore_v1').onPressed, isNull);
    expect(button(tester, 'file_version_preview_v3').onPressed, isNull);
    await tester.tap(
      find.byKey(const ValueKey('file_version_restore_v1')),
      warnIfMissed: false,
    );
    expect(events, isEmpty);
  });

  testWidgets('dims an action the caller does not offer', (tester) async {
    await pumpPanel(tester, onPreview: (_) {});

    expect(button(tester, 'file_version_preview_v1').onPressed, isNotNull);
    expect(button(tester, 'file_version_restore_v1').onPressed, isNull);
    expect(
      find.byKey(const ValueKey('refresh_button')),
      findsNothing,
      reason: 'no onRefresh, no button',
    );
  });

  testWidgets('every icon-only button carries a tooltip', (tester) async {
    await pumpPanel(tester, onPreview: (_) {}, onRestore: (_) {});

    for (final iconButton in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(iconButton.tooltip, isNotNull, reason: 'an icon says nothing');
    }
  });

  testBothViewports('names each button after its version', (
    tester,
    size,
  ) async {
    await pumpPanel(tester, size: size, onPreview: (_) {}, onRestore: (_) {});

    String tooltip(String key) => button(tester, key).tooltip!;
    expect(
      tooltip('file_version_restore_v2'),
      startsWith('Restore Final draft, '),
    );
    expect(
      tooltip('file_version_preview_v2'),
      startsWith('Preview Final draft, '),
    );
    expect(
      tooltip('file_version_restore_v1'),
      startsWith('Restore version from '),
    );
    final names = {
      for (final version in versions)
        tooltip('file_version_restore_${version.id}'),
    };
    expect(
      names,
      hasLength(versions.length),
      reason: 'no two rows sound alike',
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('announces the error and the notice', (tester, size) async {
    await pumpPanel(
      tester,
      size: size,
      error: 'Read-only.',
      notice: 'Restored.',
    );

    for (final text in ['Read-only.', 'Restored.']) {
      final live = find.ancestor(
        of: find.text(text),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.liveRegion == true,
        ),
      );
      expect(live, findsOneWidget, reason: '$text is a live region');
    }
    expect(tester.takeException(), isNull);
  });

  for (final (label, brightness) in [
    ('dark', Brightness.dark),
    ('light', Brightness.light),
  ]) {
    testWidgets('$label: the error and the notice take token colors', (
      tester,
    ) async {
      await pumpPanel(
        tester,
        brightness: brightness,
        error: 'Read-only.',
        notice: 'Restored.',
      );

      final tokens = QuarkThemeColor.classic.tokensFor(brightness);
      expect(
        tester.widget<Text>(find.text('Read-only.')).style?.color,
        tokens.error,
      );
      expect(
        tester.widget<Text>(find.text('Restored.')).style?.color,
        tokens.success,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testBothViewports('survives long labels and a long history', (
    tester,
    size,
  ) async {
    await pumpPanel(
      tester,
      size: size,
      items: [
        for (var i = 0; i < 60; i++)
          FileVersionItem(
            id: '$i',
            createdAt: DateTime(2026, 10, 11),
            sizeLabel: '1023.9 MB',
            author: 'a-username-that-goes-on-for-far-too-long ' * 3,
            label: 'A label nobody would type by hand ' * 4,
            isNamed: true,
          ),
      ],
      onPreview: (_) {},
      onCompare: (_) {},
      onRestore: (_) {},
      onDelete: (_) {},
      onSaveNamed: () {},
      onRefresh: () {},
    );

    expect(tester.takeException(), isNull);
  });

  testLargeText('lays out without clipping', (tester, size) async {
    await pumpPanel(
      tester,
      size: size,
      onPreview: (_) {},
      onCompare: (_) {},
      onRestore: (_) {},
      onDelete: (_) {},
      onSaveNamed: () {},
    );

    expect(tester.takeException(), isNull);
  });

  testBothViewports('offers Compare on every row and Delete on named ones', (
    tester,
    size,
  ) async {
    await pumpPanel(
      tester,
      size: size,
      onCompare: (_) {},
      onDelete: (_) {},
      onSaveNamed: () {},
    );

    for (final version in versions) {
      expect(
        find.byKey(ValueKey('file_version_compare_${version.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('file_version_delete_${version.id}')),
        version.isNamed ? findsOneWidget : findsNothing,
        reason: 'automatic versions are removed by retention only',
      );
    }
    expect(find.text('Name current version'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports compare, delete and save-named taps', (tester) async {
    final events = <String>[];
    await pumpPanel(
      tester,
      onCompare: (id) => events.add('compare $id'),
      onDelete: (id) => events.add('delete $id'),
      onSaveNamed: () => events.add('save'),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
    await tester.tap(find.byKey(const ValueKey('file_version_delete_v2')));
    await tester.tap(find.byKey(const ValueKey('file_versions_save_named')));
    await tester.pump();

    expect(events, ['compare v1', 'delete v2', 'save']);
  });

  testWidgets('leaves the chip out without onSaveNamed', (tester) async {
    await pumpPanel(tester);

    expect(
      find.byKey(const ValueKey('file_versions_save_named')),
      findsNothing,
    );
  });

  testWidgets('dims compare, delete and the chip while busy', (tester) async {
    final events = <String>[];
    await pumpPanel(
      tester,
      busyId: 'v3',
      onCompare: events.add,
      onDelete: events.add,
      onSaveNamed: () => events.add('save'),
    );

    expect(button(tester, 'file_version_compare_v1').onPressed, isNull);
    expect(button(tester, 'file_version_delete_v2').onPressed, isNull);
    await tester.tap(
      find.byKey(const ValueKey('file_versions_save_named')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(events, isEmpty);
  });

  testBothViewports('names compare and delete after their version', (
    tester,
    size,
  ) async {
    await pumpPanel(tester, size: size, onCompare: (_) {}, onDelete: (_) {});

    expect(
      button(tester, 'file_version_compare_v2').tooltip,
      startsWith('Compare Final draft, '),
    );
    expect(
      button(tester, 'file_version_delete_v2').tooltip,
      startsWith('Delete Final draft, '),
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'offers Compare two versions only when at least two versions exist',
    (tester, size) async {
      await pumpPanel(
        tester,
        size: size,
        onSaveNamed: () {},
        onToggleCompareMode: () {},
      );
      expect(
        find.byKey(const ValueKey('file_versions_compare_two')),
        findsOneWidget,
      );
      expect(find.text('Compare two versions'), findsOneWidget);

      await pumpPanel(
        tester,
        size: size,
        items: [versions.first],
        onSaveNamed: () {},
        onToggleCompareMode: () {},
      );
      expect(
        find.byKey(const ValueKey('file_versions_compare_two')),
        findsNothing,
        reason: 'one saved version cannot be compared with another',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('renders compare-two selection mode without overflow', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpPanel(
      tester,
      size: size,
      compareSelectedIds: const {'v1', 'v2'},
      onToggleCompareMode: () => events.add('cancel'),
      onToggleCompareVersion: (id) => events.add('toggle $id'),
      onCompareSelected: () => events.add('compare'),
      onPreview: (_) {},
      onRestore: (_) {},
    );

    expect(find.byKey(const ValueKey('version_compare_bar')), findsOneWidget);
    expect(
      find.text('Ready to compare. The earlier version is shown first.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('file_version_preview_v1')), findsNothing);
    expect(
      tester
          .widget<Checkbox>(
            find.byKey(const ValueKey('file_version_select_v1')),
          )
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<Checkbox>(
            find.byKey(const ValueKey('file_version_select_v3')),
          )
          .onChanged,
      isNull,
      reason: 'a third version cannot be added while two are picked',
    );

    await tester.tap(find.byKey(const ValueKey('file_version_select_v2')));
    await tester.tap(
      find.byKey(const ValueKey('file_versions_compare_confirm')),
    );
    await tester.tap(
      find.byKey(const ValueKey('file_versions_compare_cancel')),
    );
    await tester.pump();

    expect(events, ['toggle v2', 'compare', 'cancel']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'disables Compare until two versions are picked, and while busy',
    (tester) async {
      await pumpPanel(
        tester,
        compareSelectedIds: const {'v1'},
        onToggleCompareMode: () {},
        onToggleCompareVersion: (_) {},
        onCompareSelected: () {},
      );
      expect(find.text('Choose one more version to compare.'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('file_versions_compare_confirm')),
            )
            .onPressed,
        isNull,
      );

      await pumpPanel(
        tester,
        compareSelectedIds: const {'v1', 'v2'},
        busyId: 'comparing',
        onToggleCompareMode: () {},
        onToggleCompareVersion: (_) {},
        onCompareSelected: () {},
      );
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('file_versions_compare_confirm')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(
              find.byKey(const ValueKey('file_versions_compare_cancel')),
            )
            .onPressed,
        isNull,
      );
      expect(find.byType(QuarkLoader), findsOneWidget);
    },
  );

  testLargeText('compare-two mode lays out without clipping', (
    tester,
    size,
  ) async {
    await pumpPanel(
      tester,
      size: size,
      compareSelectedIds: const {'v1', 'v2'},
      onToggleCompareMode: () {},
      onToggleCompareVersion: (_) {},
      onCompareSelected: () {},
    );

    expect(tester.takeException(), isNull);
  });
}
