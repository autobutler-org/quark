import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_breadcrumb.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_nav_buttons.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_path_row.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_search_area.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_view_chips.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_views_menu.dart';
import 'package:quark/widgets/file_browser/file_top_bar/view_grouping_copy.dart';
import 'package:quark/widgets/layout/connection_sheet_button.dart';
import 'package:quark/widgets/layout/theme_toggle_button.dart';
import 'package:quark/widgets/notifications/notifications_bell.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../../support/file_top_bar.dart';
import '../../../support/pump.dart';
import '../../../support/tap_target_guidelines.dart';

Future<void> _pumpScaffoldBar(
  WidgetTester tester,
  PreferredSizeWidget appBar, {
  required Size size,
  ThemeData? theme,
  bool settle = false,
}) async {
  setViewport(tester, size);
  await tester.pumpWidget(
    MaterialApp(
      theme:
          theme ??
          QuarkTheme.from(
            QuarkThemeColor.classic.tokensFor(Brightness.light),
            Brightness.light,
          ),
      home: Scaffold(appBar: appBar, body: const SizedBox.shrink()),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  // #2010: home opens the landing folder, so once there it must stop looking
  // and behaving like a button — no handler, no pointer cursor.
  group('breadcrumb', () {
    Future<List<String>> pumpCrumb(
      WidgetTester tester, {
      required String currentPath,
      required String rootPath,
      double width = 600,
    }) async {
      final events = <String>[];
      final menu = MenuController();
      await pumpApp(
        tester,
        Center(
          child: SizedBox(
            width: width,
            child: FileTopBarBreadcrumb(
              currentPath: currentPath,
              rootPath: rootPath,
              navEnabled: true,
              hiddenCrumbsController: menu,
              onGoHome: () => events.add('home'),
              onPathSelected: events.add,
            ),
          ),
        ),
        brightness: Brightness.light,
        scaffold: true,
      );
      return events;
    }

    MouseCursor homeCursor(WidgetTester tester) => tester
        .widget<MouseRegion>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('file_top_bar_home')),
                matching: find.byType(MouseRegion),
              )
              .first,
        )
        .cursor;

    for (final (label, current, root) in [
      ('the real root', '', ''),
      ('a member home', '/users/alice', '/users/alice'),
    ]) {
      testWidgets('home is inert at $label', (tester) async {
        final events = await pumpCrumb(
          tester,
          currentPath: current,
          rootPath: root,
        );

        await tester.tap(find.byKey(const ValueKey('file_top_bar_home')));
        await tester.pump();

        expect(events, isEmpty);
        expect(homeCursor(tester), SystemMouseCursors.basic);
      });
    }

    testWidgets('home still goes home from a folder', (tester) async {
      final events = await pumpCrumb(
        tester,
        currentPath: '/users/alice/photos',
        rootPath: '/users/alice',
      );

      await tester.tap(find.byKey(const ValueKey('file_top_bar_home')));
      await tester.pump();

      expect(events, ['home']);
      expect(homeCursor(tester), SystemMouseCursors.click);
    });

    // #2603, #2605: home, the hidden-ancestors button and every ancestor are
    // labeled 48dp targets, while the pill keeps the height of a bar button.
    for (final size in [narrowViewport, wideViewport]) {
      final label = size == narrowViewport ? 'narrow' : 'wide';
      testWidgets('every crumb is a labeled 48dp target ($label)', (
        tester,
      ) async {
        setViewport(tester, size);
        final events = await pumpCrumb(
          tester,
          currentPath: '/photos/2024/summer/beach/day-one/morning',
          rootPath: '',
          width: size.width - 40,
        );

        final home = find.byKey(const ValueKey('file_top_bar_home'));
        expect(tester.getSize(home).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(home).height, greaterThanOrEqualTo(48));
        expect(find.byTooltip('Go to the top folder'), findsOneWidget);
        expect(
          tester
              .getSize(find.byKey(const ValueKey('file_top_bar_pill')))
              .height,
          lessThanOrEqualTo(36),
        );
        if (size == narrowViewport) {
          expect(find.byTooltip('Show hidden folders'), findsOneWidget);
        }

        // A tap in home's margin, clear of the 16px glyph, still lands.
        await tester.tapAt(tester.getTopLeft(home) + const Offset(2, 2));
        expect(events, ['home']);

        await expectTapTargetGuidelines(tester);
      });
    }

    // #3454: on a phone Search, Select and the Views menu share the path row, so
    // the breadcrumb can have less room than the current folder's name. The name
    // gives way instead of running out of the row.
    for (final (path, width) in [
      ('/docs', 100.0),
      ('/A very long folder name for a phone', 140.0),
      ('/photos/A very long folder name for a phone', 160.0),
      ('/users/alice', 91.0),
    ]) {
      testWidgets('the current folder fits $width px ($path)', (tester) async {
        await pumpCrumb(tester, currentPath: path, rootPath: '', width: width);

        expect(tester.takeException(), isNull);
        final last = path.split('/').length - 2;
        final crumb = tester.getRect(
          find.byKey(ValueKey('file_top_bar_crumb_$last')),
        );
        final pill = tester.getRect(
          find.byKey(const ValueKey('file_top_bar_pill')),
        );
        expect(crumb.right, lessThanOrEqualTo(pill.right + 0.5));
      });
    }
  });

  // #4226: a phone had two rows of icons above the first file, and the second
  // repeated what the bar already had. Compact, the bar is one row: the brand,
  // Search and Select. The path and the sort sit over the list instead.
  group('compact', () {
    Future<void> pumpBar(
      WidgetTester tester,
      Size size, {
      bool isSearchMode = false,
      VoidCallback? onSearchOpened,
    }) => _pumpScaffoldBar(
      tester,
      testFileTopBar(
        compact: true,
        isSearchMode: isSearchMode,
        onStartSelection: () {},
        onSearchOpened: onSearchOpened,
      ),
      size: size,
    );

    for (final size in [narrowViewport, wideViewport]) {
      final label = size == narrowViewport ? 'narrow' : 'wide';

      testWidgets('one row with Search and Select ($label)', (tester) async {
        await pumpBar(tester, size);

        expect(find.byType(FileTopBarPathRow), findsNothing);
        expect(find.byType(FileTopBarNavButtons), findsNothing);
        expect(
          find.byKey(const ValueKey('file_top_bar_search')),
          findsOneWidget,
        );
        expect(find.byTooltip('Select'), findsOneWidget);
        expect(tester.getSize(find.byType(QuarkAppBar)).height, kToolbarHeight);
        expect(tester.takeException(), isNull);
      });

      testWidgets('search opens a second row for the field ($label)', (
        tester,
      ) async {
        await pumpBar(tester, size, isSearchMode: true);

        expect(find.byType(FileTopBarSearchArea), findsOneWidget);
        expect(
          tester.getSize(find.byType(QuarkAppBar)).height,
          kToolbarHeight + QuarkAppBarBottom.height,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('tapping Search tells the page the field is open', (
      tester,
    ) async {
      var opened = 0;
      await pumpBar(tester, narrowViewport, onSearchOpened: () => opened++);

      await tester.tap(find.byKey(const ValueKey('file_top_bar_search')));
      await tester.pump();

      expect(opened, 1);
    });
  });

  // #3454: laid out in Roboto, as on Android: the test font draws every glyph a
  // full em wide, which would make the brand's name wider than it is on a phone.
  group('phone', () {
    setUpAll(() async {
      final fonts =
          '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
      final roboto = FontLoader('Roboto');
      for (final weight in const ['Regular', 'Medium', 'Bold']) {
        roboto.addFont(
          File(
            '$fonts/Roboto-$weight.ttf',
          ).readAsBytes().then(ByteData.sublistView),
        );
      }
      await roboto.load();
    });

    NotificationsController notifications() {
      final controller = NotificationsController(
        listNotifications: () async => const NotificationList([
          AppNotification(type: NotificationType.backupDue, link: '/0'),
        ]),
        readDisabled: () async => {},
        saveEnabled: (_, _) async => {},
        events: () => const Stream<FileEvent>.empty(),
        session: () => ValueNotifier('token'),
      )..start();
      addTearDown(controller.dispose);
      return controller;
    }

    Future<List<String>> pumpBar(WidgetTester tester, Size size) async {
      final drafts = <String>[];
      final theme = QuarkTheme.dark(themeColor: QuarkThemeColor.classic);
      await pumpApp(
        tester,
        // As AppBarTrailingHost does: the theme toggle and the app-wide
        // controls on a wide bar, one account button on a phone (#4150).
        QuarkAppBarTrailing(
          compact: QuarkAccountButton(onPressed: () {}),
          actions: [
            const AppThemeToggle(),
            ConnectionSheetButton(
              mode: ConnectionMode.local,
              onNavigate: (_) {},
            ),
            NotificationsBell(controller: notifications(), onNavigate: (_) {}),
          ],
          child: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              appBar: testFileTopBar(
                // As the page does: a draft in the field is a search.
                isSearchMode: drafts.isNotEmpty && drafts.last.isNotEmpty,
                onSearchDraft: (draft) => setState(() => drafts.add(draft)),
                onStartSelection: () {},
              ),
              body: const SizedBox.shrink(),
            ),
          ),
        ),
        size: size,
        theme: theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'Roboto'),
        ),
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      return drafts;
    }

    Finder key(String value) => find.byKey(ValueKey(value));

    const narrow = Size(360, 640);
    const wide = Size(1280, 800);

    for (final size in [narrow, wide]) {
      final label = size == narrow ? 'narrow' : 'wide';

      testWidgets('search opens a field the width of the bar ($label)', (
        tester,
      ) async {
        final drafts = await pumpBar(tester, size);

        await tester.tap(key('file_top_bar_search'));
        await tester.pump();
        await tester.pump();

        final field = find.byType(TextField);
        expect(field, findsOneWidget);
        expect(
          tester.getSize(field).width,
          greaterThanOrEqualTo(size.width * 0.8),
          reason: 'the field is most of the bar wide',
        );
        expect(
          tester.widget<TextField>(field).focusNode!.hasFocus,
          isTrue,
          reason: 'the field is focused when it opens',
        );

        await tester.enterText(field, 'mountain');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(drafts.last, 'mountain');
        expect(tester.widget<TextField>(field).controller!.text, 'mountain');
        expect(
          tester.getSize(field).width,
          greaterThanOrEqualTo(size.width * 0.8),
          reason: 'the field keeps its width once a search is running',
        );
        // Select stays reachable on the search results.
        expect(key('file_top_bar_select'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byTooltip('Close search'));
        await tester.pump();

        expect(field, findsNothing);
        expect(key('file_top_bar_home'), findsOneWidget);
        expect(key('file_top_bar_search'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('the top row fits with nothing scrolled away ($label)', (
        tester,
      ) async {
        await pumpBar(tester, size);

        final bar = tester.getRect(find.byType(AppBar));
        final rowBottom = bar.top + kToolbarHeight;
        final brand = tester.getRect(find.byType(QuarkBrandButton));
        final rects = <String, Rect>{};
        // A phone's bar has no refresh slot and folds the app-wide controls
        // into one account button (#4150).
        for (final value
            in size == narrow
                ? const ['file_top_bar_up', 'account_button']
                : const [
                    'refresh_button',
                    'file_top_bar_up',
                    'theme_toggle',
                    'connection_indicator',
                    'notifications_bell',
                  ]) {
          final rect = tester.getRect(key(value));
          rects[value] = rect;
          expect(rect.left, greaterThanOrEqualTo(brand.right), reason: value);
          expect(rect.right, lessThanOrEqualTo(bar.right + 0.5), reason: value);
          expect(
            rect.bottom,
            lessThanOrEqualTo(rowBottom + 0.5),
            reason: value,
          );
          expect(
            tester.getSize(key(value)).width,
            greaterThanOrEqualTo(QuarkBarIconButton.size),
            reason: '$value is whole, not scaled down',
          );
        }
        for (final a in rects.entries) {
          for (final b in rects.entries) {
            if (a.key.compareTo(b.key) >= 0) continue;
            final overlap = a.value.intersect(b.value);
            expect(
              overlap.width > 0.5 && overlap.height > 0.5,
              isFalse,
              reason: '${a.key} overlaps ${b.key}',
            );
          }
        }
        // Nothing in the top row hides behind a sideways scroll.
        for (final scrollable
            in find
                .descendant(
                  of: find.byType(QuarkToolbarScroller),
                  matching: find.byType(Scrollable),
                )
                .evaluate()) {
          final position =
              (scrollable as StatefulElement).state as ScrollableState;
          if (tester.getRect(find.byWidget(scrollable.widget)).top >=
              rowBottom) {
            continue;
          }
          expect(position.position.maxScrollExtent, 0);
        }

        // Search and Select moved to the second row, where they show at every
        // width.
        for (final value in const [
          'file_top_bar_search',
          'file_top_bar_select',
        ]) {
          final rect = tester.getRect(key(value));
          expect(
            rect.top,
            greaterThanOrEqualTo(rowBottom - 0.5),
            reason: value,
          );
          expect(rect.right, lessThanOrEqualTo(bar.right + 0.5), reason: value);
          expect(
            tester.widget(key(value)),
            isA<QuarkBarIconButton>(),
            reason: value,
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  });

  // #2037: Files offers List / Grid / **Unified** and never says what Unified
  // means. The word names the mode; nothing named what it does.
  group('grouping help', () {
    Future<void> pumpChips(WidgetTester tester, {required bool unified}) =>
        pumpApp(
          tester,
          FileTopBarViewChips(
            viewMode: FileBrowserViewMode.list,
            isUnifiedView: unified,
            onViewModeChanged: (_) {},
            onToggleUnifiedView: () {},
          ),
          size: const Size(1200, 800),
          brightness: Brightness.light,
          scaffold: true,
          settle: true,
        );

    testWidgets('the unified chip says what it does', (tester) async {
      await pumpChips(tester, unified: true);

      expect(find.text('Unified'), findsOneWidget);
      expect(find.byTooltip(ViewGroupingCopy.unified), findsOneWidget);
    });

    testWidgets('the per-device chip says what it does', (tester) async {
      await pumpChips(tester, unified: false);

      expect(find.text('Per-device'), findsOneWidget);
      expect(find.byTooltip(ViewGroupingCopy.perDevice), findsOneWidget);
    });

    /// #1871: an (i) beside the toggle explains both views and the device tags.
    Future<void> expectHelpOpens(WidgetTester tester) async {
      const help = ValueKey('file_top_bar_grouping_help');
      expect(find.byKey(help), findsOneWidget);
      await tester.tap(find.byKey(help));
      await tester.pumpAndSettle();

      expect(find.text(ViewGroupingCopy.helpTitle), findsOneWidget);
      for (final topic in ViewGroupingCopy.helpTopics) {
        expect(find.text(topic.heading), findsWidgets);
        expect(find.text(topic.body), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }

    testWidgets('the wide bar has an (i) that explains the views', (
      tester,
    ) async {
      await pumpChips(tester, unified: true);
      await expectHelpOpens(tester);
    });

    testWidgets('the compact Views menu has the same (i)', (tester) async {
      await pumpApp(
        tester,
        SingleChildScrollView(
          child: FileTopBarViewsMenu(
            viewMode: FileBrowserViewMode.list,
            isUnifiedView: true,
            onViewModeChanged: (_) {},
            onToggleUnifiedView: () {},
          ),
        ),
        size: narrowViewport,
        brightness: Brightness.light,
        scaffold: true,
      );
      await expectHelpOpens(tester);
    });

    test('the copy names drives, not volumes or namespaces', () {
      for (final line in [
        ViewGroupingCopy.unified,
        ViewGroupingCopy.perDevice,
        for (final topic in ViewGroupingCopy.helpTopics) topic.body,
      ]) {
        expect(line.toLowerCase(), contains('drive'));
      }
    });
  });

  // #2311: Files wears the shared QuarkAppBar, with its actions in the package
  // bar buttons, and on a phone its secondary actions collapse into the bar's
  // labeled Views menu instead of a breakpoint of its own.
  group('layout', () {
    Future<void> pumpBar(
      WidgetTester tester,
      Size size, {
      bool isSearchMode = false,
    }) => _pumpScaffoldBar(
      tester,
      testFileTopBar(isSearchMode: isSearchMode, onStartSelection: () {}),
      size: size,
      theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
      settle: true,
    );

    const narrow = Size(360, 640);
    const wide = Size(1280, 800);

    for (final size in [narrow, wide]) {
      final label = size == narrow ? 'narrow' : 'wide';

      testWidgets('is a QuarkAppBar whose actions are bar buttons ($label)', (
        tester,
      ) async {
        await pumpBar(tester, size);

        expect(find.byType(QuarkAppBar), findsOneWidget);
        // The theme toggle is app-wide now, from AppBarTrailingHost, and a
        // phone's bar has no refresh slot: it pulls to refresh (#4150).
        for (final key in [
          if (size == wide) 'refresh_button',
          'file_top_bar_up',
          'file_top_bar_search',
          'file_top_bar_select',
        ]) {
          expect(
            tester.widget(find.byKey(ValueKey(key))),
            isA<QuarkBarIconButton>(),
            reason: key,
          );
        }
        expect(
          find.byKey(const ValueKey('refresh_button')),
          size == wide ? findsOneWidget : findsNothing,
        );
        expect(find.byKey(const ValueKey('file_top_bar_home')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('wide: the create chips and view toggles sit in the path row', (
      tester,
    ) async {
      await pumpBar(tester, wide);

      expect(find.byKey(const ValueKey('file_top_bar_upload')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('file_top_bar_new_folder')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('file_top_bar_new_file')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('bar_segment_grid')), findsOneWidget);
      expect(find.byKey(const ValueKey('app_bar_bottom_menu')), findsNothing);
    });

    testWidgets('narrow: they collapse into the labeled Views menu', (
      tester,
    ) async {
      await pumpBar(tester, narrow);

      expect(find.byKey(const ValueKey('file_top_bar_upload')), findsNothing);
      final menu = find.byKey(const ValueKey('app_bar_bottom_menu'));
      expect(
        find.descendant(of: menu, matching: find.text('Views')),
        findsOneWidget,
      );

      await tester.tap(menu);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('file_top_bar_views_grid')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    // At 1200 the generic bar would stay wide, and Files' chips left the
    // breadcrumb 39 pixels (#1871): Files collapses at a width of its own.
    testWidgets('a window too narrow for every chip uses the Views menu', (
      tester,
    ) async {
      await pumpBar(tester, const Size(1200, 800));

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('file_top_bar_home')), findsOneWidget);
      expect(find.byKey(const ValueKey('file_top_bar_upload')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('file_top_bar_grouping_help')),
        findsOneWidget,
      );
    });

    testWidgets('search swaps the path row for the search field', (
      tester,
    ) async {
      await pumpBar(tester, wide, isSearchMode: true);

      expect(find.byKey(const ValueKey('file_top_bar_home')), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byKey(const ValueKey('file_top_bar_select')), findsOneWidget);
    });
  });

  // #2314: the one arrow goes up a level, so its tooltip names the folder it
  // lands in rather than promising history.
  group('nav buttons', () {
    Future<void> pumpButton(
      WidgetTester tester,
      String currentPath, {
      bool navEnabled = true,
    }) => pumpApp(
      tester,
      FileTopBarNavButtons(
        navEnabled: navEnabled,
        currentPath: currentPath,
        rootPath: '',
        onGoUp: () {},
      ),
      theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
      scaffold: true,
    );

    testWidgets('names the parent folder', (tester) async {
      await pumpButton(tester, '/docs/reports');

      expect(find.byTooltip('Back to docs'), findsOneWidget);
    });

    testWidgets('names Files when the parent is the root', (tester) async {
      await pumpButton(tester, '/docs');

      expect(find.byTooltip('Back to Files'), findsOneWidget);
    });

    for (final (label, path, navEnabled) in [
      ('at the top, where it is disabled', '', true),
      ('while navigation is disabled', '/docs/reports', false),
    ]) {
      testWidgets('has no tooltip $label', (tester) async {
        await pumpButton(tester, path, navEnabled: navEnabled);

        expect(find.byType(Tooltip), findsNothing);
      });
    }
  });
}
