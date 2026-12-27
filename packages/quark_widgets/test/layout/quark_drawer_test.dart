import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/layout/quark_drawer/quark_drawer_app_rows.dart';

import '../support/pump.dart';

/// The drawer draws a row only for a destination the caller offers, which is
/// how admin-only pages stay out of a non-admin's drawer (#1662).
void main() {
  const apps = [
    QuarkDrawerSection.files,
    QuarkDrawerSection.photos,
    QuarkDrawerSection.music,
    QuarkDrawerSection.calendar,
    QuarkDrawerSection.docs,
    QuarkDrawerSection.sheets,
    QuarkDrawerSection.slides,
    QuarkDrawerSection.books,
    QuarkDrawerSection.feeds,
    QuarkDrawerSection.chat,
    QuarkDrawerSection.vault,
  ];
  const manage = [QuarkDrawerSection.settings];

  /// Every app first and an admin's Manage rows: what an account with no
  /// pins sees.
  QuarkDrawer everyApp(
    QuarkDrawerSection active, {
    ValueChanged<QuarkDrawerSection>? onSelect,
  }) => QuarkDrawer(
    activeSection: active,
    apps: apps,
    manage: manage,
    onSelect: onSelect ?? (_) {},
  );

  /// The keys of every child the drawer's lists were handed, top to bottom.
  /// The lists are lazy and the narrow viewport is shorter than the drawer, so
  /// this reads the delegates, not the screen.
  List<String> childKeys(WidgetTester tester) {
    List<Widget> childrenOf(Widget sliver) => switch (sliver) {
      SliverList(:final SliverChildListDelegate delegate) => delegate.children,
      SliverToBoxAdapter(:final child?) => [child],
      QuarkDrawerAppRows(:final sections, :final rowBuilder) => [
        for (final section in sections) rowBuilder(section, null),
      ],
      _ => fail('unexpected sliver $sliver'),
    };
    return [
      for (final sliver
          in tester
              .widget<CustomScrollView>(find.byType(CustomScrollView))
              .slivers)
        for (final child in childrenOf(sliver))
          if (child.key case final ValueKey<String> key) key.value,
    ];
  }

  testBothViewports('lists every offered section and marks the active one', (
    tester,
    size,
  ) async {
    await pumpAt(tester, everyApp(QuarkDrawerSection.photos), size: size);

    final photos = tester.widget<ListTile>(
      find.descendant(
        of: find.byKey(const ValueKey('drawer_photos')),
        matching: find.byType(ListTile),
      ),
    );
    expect(photos.selected, isTrue);
    final files = tester.widget<ListTile>(
      find.descendant(
        of: find.byKey(const ValueKey('drawer_files')),
        matching: find.byType(ListTile),
      ),
    );
    expect(files.selected, isFalse);

    // Top to bottom: the narrow viewport is shorter than the drawer, and its
    // list only builds the rows that are scrolled into view.
    for (final label in [
      'Apps',
      for (final section in apps) section.label,
      'Manage',
      for (final section in manage) section.label,
    ]) {
      await tester.scrollUntilVisible(find.text(label), 50);
      expect(find.text(label), findsOneWidget, reason: '$label is missing');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('calls back with the section of the row tapped', (tester) async {
    final tapped = <QuarkDrawerSection>[];
    await pumpAt(
      tester,
      everyApp(QuarkDrawerSection.files, onSelect: tapped.add),
    );

    for (final section in [...apps, ...manage]) {
      // The narrow viewport is shorter than the drawer; it scrolls.
      final row = find.byKey(ValueKey('drawer_${section.name}'));
      await tester.scrollUntilVisible(row, 50);
      await tester.tap(row);
      await tester.pump();
    }

    expect(tapped, [...apps, ...manage]);
  });

  /// #4153: Trash is reached from Files and Photos, and the drawer lists
  /// only what it is handed.
  testWidgets('draws only the sections it is handed', (tester) async {
    await pumpAt(tester, everyApp(QuarkDrawerSection.files));

    expect(childKeys(tester), [
      'drawer_group_apps',
      for (final section in apps) 'drawer_${section.name}',
      'drawer_group_manage',
      for (final section in manage) 'drawer_${section.name}',
    ]);
    expect(find.byKey(const ValueKey('drawer_trash')), findsNothing);
    expect(find.byKey(const ValueKey('drawer_more_apps')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps the order it is handed', (tester) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        apps: const [
          QuarkDrawerSection.calendar,
          QuarkDrawerSection.photos,
          QuarkDrawerSection.files,
        ],
        manage: const [QuarkDrawerSection.settings],
        onSelect: (_) {},
      ),
    );

    expect(childKeys(tester), [
      'drawer_group_apps',
      'drawer_calendar',
      'drawer_photos',
      'drawer_files',
      'drawer_group_manage',
      'drawer_settings',
    ]);
  });

  testWidgets('labels each group only when it has a row', (tester) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        apps: const [QuarkDrawerSection.files],
        onSelect: (_) {},
      ),
    );
    expect(childKeys(tester), ['drawer_group_apps', 'drawer_files']);
    expect(find.text('Manage'), findsNothing);

    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.settings,
        manage: const [QuarkDrawerSection.settings],
        onSelect: (_) {},
      ),
    );
    expect(childKeys(tester), ['drawer_group_manage', 'drawer_settings']);
    expect(find.text('Apps'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('drawer_group_manage')),
        matching: find.byType(Divider),
      ),
      findsNothing,
      reason: 'with nothing above it, the header already separates it',
    );
    expect(tester.takeException(), isNull);
  });

  group('More apps (#4153)', () {
    QuarkDrawer withMore({
      required bool expanded,
      ValueChanged<bool>? onMoreAppsChanged,
      ValueChanged<QuarkDrawerSection>? onSelect,
      bool hasUnreadChat = false,
    }) => QuarkDrawer(
      activeSection: QuarkDrawerSection.photos,
      apps: const [
        QuarkDrawerSection.photos,
        QuarkDrawerSection.files,
        QuarkDrawerSection.calendar,
      ],
      moreApps: const [QuarkDrawerSection.music, QuarkDrawerSection.chat],
      moreAppsExpanded: expanded,
      onMoreAppsChanged: onMoreAppsChanged ?? (_) {},
      manage: const [QuarkDrawerSection.settings],
      onSelect: onSelect ?? (_) {},
      hasUnreadChat: hasUnreadChat,
    );

    testWidgets('closed, it hides the rest of the apps', (tester) async {
      await pumpAt(tester, withMore(expanded: false));

      expect(childKeys(tester), [
        'drawer_group_apps',
        'drawer_photos',
        'drawer_files',
        'drawer_calendar',
        'drawer_more_apps',
        'drawer_group_manage',
        'drawer_settings',
      ]);
      expect(find.text('More apps'), findsOneWidget);
      expect(find.byIcon(QuarkIcons.expand_more), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('open, it lists them under itself', (tester) async {
      await pumpAt(tester, withMore(expanded: true));

      expect(childKeys(tester), [
        'drawer_group_apps',
        'drawer_photos',
        'drawer_files',
        'drawer_calendar',
        'drawer_more_apps',
        'drawer_music',
        'drawer_chat',
        'drawer_group_manage',
        'drawer_settings',
      ]);
      expect(find.byIcon(QuarkIcons.expand_less), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping it asks for the other state and keeps none', (
      tester,
    ) async {
      final asked = <bool>[];
      await pumpAt(
        tester,
        withMore(expanded: false, onMoreAppsChanged: asked.add),
      );
      await tester.tap(find.byKey(const ValueKey('drawer_more_apps')));
      await tester.pump();
      // The caller owns the state, so nothing opened yet.
      expect(find.byKey(const ValueKey('drawer_music')), findsNothing);

      await pumpAt(
        tester,
        withMore(expanded: true, onMoreAppsChanged: asked.add),
      );
      await tester.tap(find.byKey(const ValueKey('drawer_more_apps')));
      await tester.pump();

      expect(asked, [true, false]);
    });

    testWidgets('a row under it calls back like any other', (tester) async {
      final tapped = <QuarkDrawerSection>[];
      await pumpAt(tester, withMore(expanded: true, onSelect: tapped.add));

      await tester.tap(find.byKey(const ValueKey('drawer_music')));
      expect(tapped, [QuarkDrawerSection.music]);
    });

    testWidgets('a screen reader hears whether it is open', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, withMore(expanded: false));
      expect(
        tester.getSemantics(find.byKey(const ValueKey('drawer_more_apps'))),
        isSemantics(
          label: 'More apps',
          hasExpandedState: true,
          isExpanded: false,
          hasTapAction: true,
        ),
      );

      await pumpAt(tester, withMore(expanded: true));
      expect(
        tester.getSemantics(find.byKey(const ValueKey('drawer_more_apps'))),
        isSemantics(
          label: 'More apps',
          hasExpandedState: true,
          isExpanded: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('carries the unread dot while it hides Chat', (tester) async {
      await pumpAt(tester, withMore(expanded: false, hasUnreadChat: true));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('drawer_more_apps')),
          matching: find.byKey(const ValueKey('drawer_more_apps_unread')),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('drawer_chat_unread')), findsNothing);

      await pumpAt(tester, withMore(expanded: true, hasUnreadChat: true));
      expect(
        find.byKey(const ValueKey('drawer_more_apps_unread')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('drawer_chat_unread')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('the Apps label is a heading under the header', (tester) async {
    await pumpAt(tester, everyApp(QuarkDrawerSection.files));

    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.text('Apps')),
      matchesSemantics(label: 'Apps', isHeader: true),
    );
    handle.dispose();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('drawer_group_apps')),
        matching: find.byType(Divider),
      ),
      findsNothing,
      reason: 'the header already separates it',
    );
    expect(tester.takeException(), isNull);
  });

  final manageLabel = find.byKey(const ValueKey('drawer_group_manage'));

  testBothViewports('the Manage label is a heading in line with the rows', (
    tester,
    size,
  ) async {
    await pumpAt(tester, everyApp(QuarkDrawerSection.files), size: size);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('drawer_settings')),
      50,
    );

    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.text('Manage')),
      matchesSemantics(label: 'Manage', isHeader: true),
    );
    handle.dispose();
    expect(
      tester.getTopLeft(find.text('Manage')).dx,
      tester
          .getTopLeft(
            find.descendant(
              of: find.byKey(const ValueKey('drawer_settings')),
              matching: find.byType(Icon),
            ),
          )
          .dx,
    );
  });

  for (final themeColor in [QuarkThemeColor.magenta, QuarkThemeColor.lime]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '${themeColor.name} ${brightness.name}: the Manage label is legible',
        (tester) async {
          await pumpAt(
            tester,
            QuarkDrawer(
              activeSection: QuarkDrawerSection.files,
              apps: const [QuarkDrawerSection.files],
              manage: const [QuarkDrawerSection.settings],
              onSelect: (_) {},
            ),
            brightness: brightness,
            themeColor: themeColor,
          );

          final tokens = themeColor.tokensFor(brightness);
          final color = tester
              .renderObject<RenderParagraph>(find.text('Manage'))
              .text
              .style!
              .color!;
          expect(color, tokens.chromeSecondaryForeground);
          expect(
            contrastRatio(color, tokens.chrome),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            tester
                .widget<Divider>(
                  find.descendant(
                    of: manageLabel,
                    matching: find.byType(Divider),
                  ),
                )
                .color,
            tokens.chromeBorder,
          );
        },
      );
    }
  }

  // #1812: left-handed mode moves the drawer to the other edge. What is in the
  // drawer reads the way it always does.
  testBothViewports('left-handed mode leaves the groups as they are', (
    tester,
    size,
  ) async {
    Future<double> labelStart({required bool leftHanded}) async {
      await pumpAt(
        tester,
        QuarkHandedness(
          leftHanded: leftHanded,
          child: everyApp(QuarkDrawerSection.files),
        ),
        size: size,
      );
      await tester.scrollUntilVisible(manageLabel, 50);
      expect(tester.takeException(), isNull);
      return tester.getTopLeft(find.text('Manage')).dx;
    }

    final rightHanded = await labelStart(leftHanded: false);
    expect(await labelStart(leftHanded: true), rightHanded);
  });

  testLargeText('the Manage label is not clipped', (tester, size) async {
    await pumpAt(tester, everyApp(QuarkDrawerSection.files), size: size);
    await tester.scrollUntilVisible(manageLabel, 50);

    expect(find.text('Manage'), findsOneWidget);
    expectNoClippedText(tester);
    expect(tester.takeException(), isNull);
  });

  /// #2033: with more than one Quark saved, nothing in the signed-in app said
  /// which one was on screen, so an upload could land on the wrong device
  /// without a single hint beforehand.
  testWidgets('names the Quark it is signed in to', (tester) async {
    await pumpAt(
      tester,
      const QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        hosts: [HostItem(name: 'Cabin', address: 'cabin.local:8443')],
        activeHostIndex: 0,
      ),
    );

    expect(find.text('Cabin'), findsOneWidget);
    expect(find.text('cabin.local:8443'), findsOneWidget);
  });

  /// #4153: on a phone the header is the Quark's name and nothing else, so
  /// the apps start higher.
  testWidgets('a phone header is the name and the switcher alone', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        hosts: const [
          HostItem(name: 'Home', address: 'quark.home.local'),
          HostItem(name: 'Cabin', address: 'cabin.local:8443'),
        ],
        activeHostIndex: 0,
        onSelectHost: (_) {},
      ),
      size: narrowViewport,
    );

    expect(find.text('Home'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.unfold_more), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_wordmark')), findsNothing);
    expect(find.text('quark.home.local'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('falls back to the product name when no host is passed', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkDrawer(activeSection: QuarkDrawerSection.files),
      size: narrowViewport,
    );

    expect(find.text('Quark'), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_host')), findsNothing);
  });

  testWidgets('a long nickname and address do not overflow a phone', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        hosts: [
          HostItem(
            name: 'The Quark in the basement behind the water heater',
            address: 'https://quark-in-the-basement.home.local:8443',
          ),
          HostItem(name: 'Cabin', address: 'cabin.local'),
        ],
        activeHostIndex: 0,
        onSelectHost: _ignore,
      ),
      size: narrowViewport,
    );

    expect(tester.takeException(), isNull);
  });

  /// #2230: switching Quarks directly from the drawer.
  const hosts = [
    HostItem(name: 'Home', address: 'quark.home.local'),
    HostItem(name: 'Cabin', address: 'cabin.local:8443'),
  ];

  testWidgets('a single Quark is a label, not a menu', (tester) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        hosts: const [HostItem(name: 'Home', address: 'quark.home.local')],
        activeHostIndex: 0,
        onSelectHost: (_) => fail('no menu to select from'),
      ),
    );

    expect(find.text('Home'), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_host_header')), findsNothing);
    expect(find.byIcon(QuarkIcons.unfold_more), findsNothing);
  });

  testWidgets('lists every Quark with the active one checked', (tester) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        hosts: hosts,
        activeHostIndex: 1,
        onSelectHost: (_) {},
      ),
    );

    expect(find.byIcon(QuarkIcons.unfold_more), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('drawer_host_header')));
    await tester.pumpAndSettle();

    final home = tester.widget<CheckedPopupMenuItem<int>>(
      find.byKey(const ValueKey('drawer_host_0')),
    );
    final cabin = tester.widget<CheckedPopupMenuItem<int>>(
      find.byKey(const ValueKey('drawer_host_1')),
    );
    expect(home.checked, isFalse);
    expect(cabin.checked, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('picking a Quark calls back with its index', (tester) async {
    final picked = <int>[];
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        hosts: hosts,
        activeHostIndex: 0,
        onSelectHost: picked.add,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('drawer_host_header')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drawer_host_1')));
    await tester.pumpAndSettle();

    expect(picked, [1]);
  });

  testBothViewports('the menu opens under the switcher icon', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        hosts: hosts,
        activeHostIndex: 0,
        onSelectHost: (_) {},
      ),
      size: size,
    );

    final icon = tester.getRect(find.byIcon(QuarkIcons.unfold_more));
    await tester.tap(find.byKey(const ValueKey('drawer_host_header')));
    await tester.pumpAndSettle();

    final menu = tester.getRect(
      find
          .ancestor(
            of: find.byKey(const ValueKey('drawer_host_0')),
            matching: find.byType(Material),
          )
          .last,
    );
    expect(menu.right, closeTo(icon.right, 1));
    expect(menu.top, greaterThanOrEqualTo(icon.bottom));
    expect(find.byTooltip('Switch Quark'), findsNothing);
  });

  // #2740: the drawer is colored chrome under a derived theme color.
  for (final brightness in Brightness.values) {
    testWidgets('${brightness.name}: the rows wear the chrome colors', (
      tester,
    ) async {
      await pumpAt(
        tester,
        QuarkDrawer(
          activeSection: QuarkDrawerSection.photos,
          apps: const [
            QuarkDrawerSection.files,
            QuarkDrawerSection.photos,
            QuarkDrawerSection.slides,
          ],
          onSelect: (_) {},
        ),
        brightness: brightness,
        themeColor: QuarkThemeColor.magenta,
      );

      final tokens = QuarkThemeColor.magenta.tokensFor(brightness);
      Color textColor(String label) => tester
          .renderObject<RenderParagraph>(find.text(label))
          .text
          .style!
          .color!;
      Color iconColor(String key) => IconTheme.of(
        tester.element(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(Icon),
          ),
        ),
      ).color!;

      expect(
        tester
            .widget<Material>(
              find
                  .descendant(
                    of: find.byType(Drawer),
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .color,
        tokens.chrome,
      );
      expect(textColor('Files'), tokens.chromeForeground);
      expect(iconColor('drawer_files'), tokens.chromeSecondaryForeground);
      // The active row is the accent as chrome draws it.
      expect(textColor('Photos'), tokens.chromePrimary);
      expect(iconColor('drawer_photos'), tokens.chromePrimary);
      expect(find.byType(DrawerHeader), findsNothing);
      final wordmark = tester
          .renderObject<RenderParagraph>(find.text('Quark'))
          .text;
      expect(wordmark.style!.color, tokens.chromeForeground);
      expect(wordmark.style!.fontFamily, 'packages/quark_widgets/Newsreader');
      final shift = tester.widget<Transform>(
        find.descendant(
          of: find.byKey(const ValueKey('drawer_wordmark')),
          matching: find.byType(Transform),
        ),
      );
      expect(shift.transform.getTranslation().y, closeTo(2.4, 0.01));
      expect(tester.takeException(), isNull);
    });
  }

  // The header sits on the canvas, so its text has to clear the chrome
  // surface, whichever way the theme flipped.
  for (final themeColor in [QuarkThemeColor.blue, QuarkThemeColor.lime]) {
    for (final brightness in Brightness.values) {
      testBothViewports(
        '${themeColor.name} ${brightness.name}: the header text is legible',
        (tester, size) async {
          await pumpAt(
            tester,
            QuarkDrawer(
              activeSection: QuarkDrawerSection.files,
              hosts: const [
                HostItem(name: 'Home Quark', address: 'quark.local'),
                HostItem(name: 'Office', address: 'office.local'),
              ],
              activeHostIndex: 0,
              onSelectHost: (_) {},
              apps: const [QuarkDrawerSection.files],
              onSelect: (_) {},
            ),
            size: size,
            brightness: brightness,
            themeColor: themeColor,
          );

          final tokens = themeColor.tokensFor(brightness);
          expect(find.byType(DrawerHeader), findsNothing);
          final fill = tokens.chrome;

          final inHeader = find.descendant(
            of: find.byKey(const ValueKey('drawer_host')),
            matching: find.byType(RichText),
          );
          final paragraphs = tester.renderObjectList<RenderParagraph>(inHeader);
          // A phone's header is the host name and the switcher glyph; a
          // wider one adds "Quark" above and the address below (#4153).
          expect(paragraphs, hasLength(size == narrowViewport ? 2 : 4));
          for (final paragraph in paragraphs) {
            // Muted lines are the foreground at reduced alpha, so measure
            // what is painted: the color over the fill.
            final painted = Color.alphaBlend(
              paragraph.text.style!.color!,
              fill,
            );
            expect(
              contrastRatio(painted, fill),
              greaterThanOrEqualTo(4.5),
              reason: '"${paragraph.text.toPlainText()}"',
            );
          }
        },
      );
    }
  }

  // #2424: the Chat row says when a channel has unread messages.
  testWidgets('marks the Chat row when chat has unread messages', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        apps: const [QuarkDrawerSection.files, QuarkDrawerSection.chat],
        onSelect: (_) {},
        hasUnreadChat: true,
      ),
    );

    final dot = find.descendant(
      of: find.byKey(const ValueKey('drawer_chat')),
      matching: find.byKey(const ValueKey('drawer_chat_unread')),
    );
    expect(dot, findsOneWidget);
    // Not color alone: a screen reader hears it.
    expect(find.bySemanticsLabel(RegExp('Unread messages')), findsOneWidget);
    expect(tester.getSize(dot), const Size.square(8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('draws no unread dot by default', (tester) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        apps: const [QuarkDrawerSection.chat],
        onSelect: (_) {},
      ),
      size: narrowViewport,
    );

    expect(find.byKey(const ValueKey('drawer_chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_chat_unread')), findsNothing);
  });

  testWidgets('draws no unread dot without a Chat row', (tester) async {
    await pumpAt(
      tester,
      QuarkDrawer(
        activeSection: QuarkDrawerSection.files,
        apps: const [QuarkDrawerSection.files],
        onSelect: (_) {},
        hasUnreadChat: true,
      ),
      size: narrowViewport,
    );

    expect(find.byKey(const ValueKey('drawer_chat')), findsNothing);
    expect(find.byKey(const ValueKey('drawer_chat_unread')), findsNothing);
  });

  testBothViewports('drawer rows stay compact with 48dp touch targets', (
    tester,
    size,
  ) async {
    await pumpAt(tester, everyApp(QuarkDrawerSection.files), size: size);

    expect(
      tester.getSize(find.byKey(const ValueKey('drawer_files'))).height,
      kMinInteractiveDimension,
    );
    if (size == wideViewport) {
      final last = find.byKey(const ValueKey('drawer_settings'));
      expect(last, findsOneWidget);
      expect(tester.getRect(last).bottom, lessThanOrEqualTo(size.height));
    }
    await expectTapTargetGuidelines(tester);
  });

  group('Pinning (#4662)', () {
    testWidgets('right-click offers to pin or unpin a row', (tester) async {
      final changes = <(QuarkDrawerSection, bool)>[];
      await pumpAt(
        tester,
        QuarkDrawer(
          activeSection: QuarkDrawerSection.files,
          apps: const [QuarkDrawerSection.files, QuarkDrawerSection.photos],
          moreApps: const [QuarkDrawerSection.chat],
          moreAppsExpanded: true,
          onMoreAppsChanged: (_) {},
          pinnedApps: const {QuarkDrawerSection.photos},
          onPinChanged: (section, pin) => changes.add((section, pin)),
          onSelect: (_) {},
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('drawer_photos')),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
      expect(find.text(QuarkDrawer.unpinLabel), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('drawer_unpin_photos')));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('drawer_chat')),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
      expect(find.text(QuarkDrawer.pinLabel), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('drawer_pin_chat')));
      await tester.pumpAndSettle();

      expect(changes, [
        (QuarkDrawerSection.photos, false),
        (QuarkDrawerSection.chat, true),
      ]);
    });

    // #5731: a phone has no right-click, and holding a row that can be dragged
    // lifts it.
    testWidgets('a long press offers it on a row that cannot be dragged', (
      tester,
    ) async {
      await pumpAt(
        tester,
        QuarkDrawer(
          activeSection: QuarkDrawerSection.files,
          apps: const [QuarkDrawerSection.files, QuarkDrawerSection.photos],
          moreApps: const [QuarkDrawerSection.chat],
          moreAppsExpanded: true,
          onMoreAppsChanged: (_) {},
          onAppsReordered: (_) {},
          onPinChanged: (_, _) {},
          onSelect: (_) {},
        ),
      );

      await tester.longPress(find.byKey(const ValueKey('drawer_photos')));
      await tester.pumpAndSettle();
      expect(find.text(QuarkDrawer.pinLabel), findsNothing);

      await tester.longPress(find.byKey(const ValueKey('drawer_chat')));
      await tester.pumpAndSettle();
      expect(find.text(QuarkDrawer.pinLabel), findsOneWidget);
    });

    testWidgets('non-pinnable and manage rows ignore right-click', (
      tester,
    ) async {
      await pumpAt(
        tester,
        QuarkDrawer(
          activeSection: QuarkDrawerSection.files,
          apps: const [QuarkDrawerSection.files, QuarkDrawerSection.music],
          manage: const [QuarkDrawerSection.settings],
          pinnableApps: const {QuarkDrawerSection.files},
          onPinChanged: (_, _) => fail('non-pinnable row should not pin'),
          onSelect: (_) {},
        ),
      );

      for (final name in ['music', 'settings']) {
        await tester.tap(
          find.byKey(ValueKey('drawer_$name')),
          buttons: kSecondaryButton,
        );
        await tester.pumpAndSettle();
        expect(find.text(QuarkDrawer.pinLabel), findsNothing);
      }
    });
  });

  group('Reordering (#5264)', () {
    const files = QuarkDrawerSection.files;
    const photos = QuarkDrawerSection.photos;
    const music = QuarkDrawerSection.music;
    const chat = QuarkDrawerSection.chat;
    const vault = QuarkDrawerSection.vault;

    late List<List<QuarkDrawerSection>> top;
    late List<List<QuarkDrawerSection>> more;
    late List<QuarkDrawerSection> selected;
    setUp(() {
      top = [];
      more = [];
      selected = [];
    });

    QuarkDrawer reorderable() => QuarkDrawer(
      activeSection: files,
      apps: const [files, photos, music],
      moreApps: const [chat, vault],
      moreAppsExpanded: true,
      onMoreAppsChanged: (_) {},
      onPinChanged: (_, _) {},
      manage: manage,
      onAppsReordered: top.add,
      onMoreAppsReordered: more.add,
      onSelect: selected.add,
    );

    Finder row(QuarkDrawerSection section) =>
        find.byKey(ValueKey('drawer_${section.name}'));

    /// Holds [section] for [hold], drags it by [rows] rows, and lets go.
    Future<void> holdAndDrag(
      WidgetTester tester,
      QuarkDrawerSection section, {
      required Duration hold,
      required double rows,
    }) async {
      final height = tester.getSize(row(section)).height;
      final gesture = await tester.startGesture(tester.getCenter(row(section)));
      await tester.pump(hold);
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(Offset(0, height * rows / 10));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    const longEnough = Duration(milliseconds: 850);

    testBothViewports('no row has a menu button', (tester, size) async {
      await pumpAt(tester, reorderable(), size: size);

      expect(find.byType(QuarkMenuButton), findsNothing);
      await expectTapTargetGuidelines(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('holding a row and dragging it moves it', (tester) async {
      await pumpAt(tester, reorderable());

      await holdAndDrag(tester, files, hold: longEnough, rows: 1.2);
      expect(top, [
        [photos, files, music],
      ]);

      await holdAndDrag(tester, music, hold: longEnough, rows: -2.2);
      expect(top.last, [music, files, photos]);
      expect(more, isEmpty);
      expect(selected, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the platform long press is too short to move a row', (
      tester,
    ) async {
      await pumpAt(tester, reorderable());

      await holdAndDrag(
        tester,
        files,
        hold: const Duration(milliseconds: 700),
        rows: 1.2,
      );

      expect(top, isEmpty);
    });

    testWidgets('a tap still opens the app', (tester) async {
      await pumpAt(tester, reorderable());

      await tester.tap(row(photos));
      await tester.pumpAndSettle();

      expect(selected, [photos]);
      expect(top, isEmpty);
    });

    testWidgets('a hold without a drag changes nothing', (tester) async {
      await pumpAt(tester, reorderable());

      await holdAndDrag(tester, photos, hold: longEnough, rows: 0);

      expect(top, isEmpty);
      expect(selected, isEmpty);
    });

    testWidgets('More apps is its own list', (tester) async {
      await pumpAt(tester, reorderable());

      await holdAndDrag(tester, vault, hold: longEnough, rows: -1.2);
      expect(more, [
        [vault, chat],
      ]);

      await holdAndDrag(tester, chat, hold: longEnough, rows: -4);
      expect(top, isEmpty);
    });

    testWidgets('a Manage row and a lone app stay put', (tester) async {
      await pumpAt(
        tester,
        QuarkDrawer(
          activeSection: files,
          apps: const [files],
          manage: manage,
          onAppsReordered: top.add,
          onSelect: (_) {},
        ),
      );

      await holdAndDrag(tester, files, hold: longEnough, rows: 1);
      await holdAndDrag(
        tester,
        QuarkDrawerSection.settings,
        hold: longEnough,
        rows: -1,
      );

      expect(top, isEmpty);
    });

    testWidgets('a screen reader can move a row', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpAt(tester, reorderable());

      final labels = [
        for (final id
            in tester
                    .getSemantics(row(photos))
                    .getSemanticsData()
                    .customSemanticsActionIds ??
                const <int>[])
          CustomSemanticsAction.getAction(id)?.label,
      ];
      expect(labels, containsAll(['Move up', 'Move down']));
      semantics.dispose();
    });

    testWidgets('the lifted row wears the chrome', (tester) async {
      await pumpAt(
        tester,
        reorderable(),
        themeColor: QuarkThemeColor.lime,
        brightness: Brightness.light,
      );
      final tokens = QuarkThemeColor.lime.tokensFor(Brightness.light);

      final gesture = await tester.startGesture(tester.getCenter(row(photos)));
      await tester.pump(longEnough);
      await gesture.moveBy(const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 300));

      final lifted = tester.widget<Material>(
        find.ancestor(of: row(photos), matching: find.byType(Material)).first,
      );
      expect(lifted.color, tokens.chrome);
      final icon = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.descendant(of: row(photos), matching: find.byType(Icon)),
          matching: find.byType(RichText),
        ),
      );
      expect(icon.text.style!.color, tokens.chromeSecondaryForeground);
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });
}

void _ignore(int _) {}
