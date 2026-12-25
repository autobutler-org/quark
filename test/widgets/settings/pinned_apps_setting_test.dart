import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/settings/pinned_apps_setting.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/text_scale.dart';

/// Settings › Account card pinning apps to the top of the drawer (#4662).
void main() {
  Future<void> pumpSetting(
    WidgetTester tester, {
    required Set<GrantableApp> availableApps,
    required List<GrantableApp> pinnedApps,
    required ValueChanged<List<GrantableApp>> onChanged,
    GrantableApp? landingApp,
    bool isBusy = false,
    String? error,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: PinnedAppsSetting(
              availableApps: availableApps,
              pinnedApps: pinnedApps,
              landingApp: landingApp,
              isBusy: isBusy,
              error: error,
              onChanged: onChanged,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'explains empty, unpinned, automatic, and explicit landing copy',
    (tester) async {
      await pumpSetting(
        tester,
        availableApps: const {},
        pinnedApps: const [],
        onChanged: (_) {},
      );
      expect(
        find.text('No apps are currently enabled on your account.'),
        findsOneWidget,
      );
      expect(find.byType(PinnedAppsPicker), findsNothing);

      await pumpSetting(
        tester,
        availableApps: const {
          GrantableApp.files,
          GrantableApp.photos,
          GrantableApp.chat,
        },
        pinnedApps: const [],
        onChanged: (_) {},
      );
      expect(
        find.text(
          'Pin apps to keep them at the top of the drawer. Everything else '
          'moves under More apps.',
        ),
        findsOneWidget,
      );

      await pumpSetting(
        tester,
        availableApps: const {
          GrantableApp.files,
          GrantableApp.photos,
          GrantableApp.chat,
        },
        pinnedApps: const [GrantableApp.photos],
        landingApp: null,
        onChanged: (_) {},
      );
      expect(
        find.text(
          'Pinned apps appear at the top of the drawer in this order, after '
          'Files.',
        ),
        findsOneWidget,
      );

      await pumpSetting(
        tester,
        availableApps: const {
          GrantableApp.files,
          GrantableApp.photos,
          GrantableApp.chat,
        },
        pinnedApps: const [GrantableApp.chat],
        landingApp: GrantableApp.photos,
        onChanged: (_) {},
      );
      expect(
        find.text(
          'Pinned apps appear at the top of the drawer in this order, after '
          'Photos.',
        ),
        findsOneWidget,
      );

      // A pinned opening app sits where its pin is (#5264).
      await pumpSetting(
        tester,
        availableApps: const {GrantableApp.files, GrantableApp.photos},
        pinnedApps: const [GrantableApp.photos, GrantableApp.files],
        landingApp: GrantableApp.files,
        onChanged: (_) {},
      );
      expect(
        find.text('Pinned apps appear at the top of the drawer in this order.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('emits pin toggles and reorder updates', (tester) async {
    final updates = <List<GrantableApp>>[];
    await pumpSetting(
      tester,
      availableApps: const {
        GrantableApp.files,
        GrantableApp.photos,
        GrantableApp.chat,
      },
      pinnedApps: const [GrantableApp.photos, GrantableApp.chat],
      onChanged: updates.add,
    );

    await tester.tap(find.byKey(const ValueKey('settings_pinned_apps_files')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('settings_pinned_apps_up_chat')),
    );
    await tester.pump();

    expect(updates, [
      [GrantableApp.photos, GrantableApp.chat, GrantableApp.files],
      [GrantableApp.chat, GrantableApp.photos],
    ]);
  });

  testWidgets('shows busy loader, disables picker, and renders error copy', (
    tester,
  ) async {
    await pumpSetting(
      tester,
      availableApps: const {GrantableApp.files, GrantableApp.photos},
      pinnedApps: const [GrantableApp.photos],
      isBusy: true,
      error: "Couldn't save your pinned apps.",
      onChanged: (_) => fail('should be disabled while busy'),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text("Couldn't save your pinned apps."), findsOneWidget);
    expect(
      tester.widget<PinnedAppsPicker>(find.byType(PinnedAppsPicker)).onChanged,
      isNull,
    );
  });

  testLargeText('pinned apps card lays out', (tester, _) async {
    await pumpSetting(
      tester,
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
      landingApp: GrantableApp.files,
      onChanged: (_) {},
    );

    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });
}
