import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Picker for pinning apps to the top of the drawer and ordering them (#4662).
void main() {
  testWidgets(
    'filters to available apps, preserves pin order, and puts rest in canonical order',
    (tester) async {
      await pumpAt(
        tester,
        const SingleChildScrollView(
          padding: EdgeInsets.all(16),
          child: PinnedAppsPicker(
            availableApps: {
              GrantableApp.files,
              GrantableApp.photos,
              GrantableApp.chat,
            },
            // Vault is ungranted and Photos is duplicated; both should be cleaned.
            pinnedApps: [
              GrantableApp.vault,
              GrantableApp.chat,
              GrantableApp.photos,
              GrantableApp.chat,
            ],
          ),
        ),
      );

      expect(find.byKey(const ValueKey('pinned_apps_vault')), findsNothing);
      expect(
        find.byKey(const ValueKey('pinned_apps_item_chat')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pinned_apps_item_photos')),
        findsOneWidget,
      );

      final chatTop = tester
          .getTopLeft(find.byKey(const ValueKey('pinned_apps_item_chat')))
          .dy;
      final photosTop = tester
          .getTopLeft(find.byKey(const ValueKey('pinned_apps_item_photos')))
          .dy;
      final filesTop = tester
          .getTopLeft(find.byKey(const ValueKey('pinned_apps_files')))
          .dy;
      expect(chatTop, lessThan(photosTop));
      expect(photosTop, lessThan(filesTop));
    },
  );

  testWidgets('toggling switches pins and unpins apps', (tester) async {
    final updates = <List<GrantableApp>>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: PinnedAppsPicker(
          availableApps: const {
            GrantableApp.files,
            GrantableApp.photos,
            GrantableApp.chat,
          },
          pinnedApps: const [GrantableApp.photos],
          onChanged: updates.add,
        ),
      ),
    );

    // Only one app pinned: no move buttons shown yet.
    expect(find.byKey(const ValueKey('pinned_apps_up_photos')), findsNothing);
    expect(find.byKey(const ValueKey('pinned_apps_down_photos')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('pinned_apps_chat')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pinned_apps_photos')));
    await tester.pump();

    expect(updates, [
      [GrantableApp.photos, GrantableApp.chat],
      const <GrantableApp>[],
    ]);
  });

  testWidgets('move buttons and drag reorder respect boundaries', (
    tester,
  ) async {
    final updates = <List<GrantableApp>>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: PinnedAppsPicker(
          availableApps: const {
            GrantableApp.files,
            GrantableApp.photos,
            GrantableApp.chat,
          },
          pinnedApps: const [
            GrantableApp.files,
            GrantableApp.photos,
            GrantableApp.chat,
          ],
          onChanged: updates.add,
        ),
      ),
    );

    // Boundary controls stay disabled at the top and bottom.
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('pinned_apps_up_files')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('pinned_apps_down_chat')),
          )
          .onPressed,
      isNull,
    );

    await tester.tap(find.byKey(const ValueKey('pinned_apps_up_photos')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pinned_apps_down_photos')));
    await tester.pump();

    // Direct ReorderableListView.onReorderItem receives the post-removal index.
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    list.onReorderItem!(0, 2);

    expect(updates, [
      [GrantableApp.photos, GrantableApp.files, GrantableApp.chat],
      [GrantableApp.files, GrantableApp.chat, GrantableApp.photos],
      [GrantableApp.photos, GrantableApp.chat, GrantableApp.files],
    ]);
  });

  testWidgets('null onChanged disables every switch and reorder button', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(
        padding: EdgeInsets.all(16),
        child: PinnedAppsPicker(
          availableApps: {
            GrantableApp.files,
            GrantableApp.photos,
            GrantableApp.chat,
          },
          pinnedApps: [GrantableApp.files, GrantableApp.photos],
        ),
      ),
    );

    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('pinned_apps_files')))
          .onChanged,
      isNull,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('pinned_apps_chat')),
          )
          .onChanged,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('pinned_apps_down_files')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('pinned_apps_up_photos')),
          )
          .onPressed,
      isNull,
    );
  });

  testBothViewports('meets tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: PinnedAppsPicker(
          availableApps: const {
            GrantableApp.files,
            GrantableApp.photos,
            GrantableApp.calendar,
            GrantableApp.chat,
          },
          pinnedApps: const [
            GrantableApp.photos,
            GrantableApp.calendar,
            GrantableApp.chat,
          ],
          onChanged: (_) {},
        ),
      ),
      size: size,
    );

    await expectTapTargetGuidelines(tester);
    expect(tester.takeException(), isNull);
  });

  testLargeText('meets tap target guidelines with three pins', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: PinnedAppsPicker(
          availableApps: const {
            GrantableApp.files,
            GrantableApp.photos,
            GrantableApp.calendar,
            GrantableApp.chat,
          },
          pinnedApps: const [
            GrantableApp.photos,
            GrantableApp.calendar,
            GrantableApp.chat,
          ],
          onChanged: (_) {},
        ),
      ),
      size: size,
    );

    await expectTapTargetGuidelines(tester);
    expectNoClippedText(tester);
    expect(tester.takeException(), isNull);
  });
}
