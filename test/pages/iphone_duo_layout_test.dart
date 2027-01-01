import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:data_table/data_sheet.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_collections_controller.dart';
import 'package:quark/controllers/book_notes_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/look_back_controller.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/controllers/photo_comment_summaries_controller.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/controllers/reading_insights_controller.dart';
import 'package:quark/controllers/recently_deleted_controller.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/models/book_edit.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/look_back.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_artist.dart';
import 'package:quark/models/music_genre.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/reading_goals.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/models/reading_stats.dart';
import 'package:quark/widgets/books/books_body.dart';
import 'package:quark/pages/books_page.dart';
import 'package:quark/pages/calendar_page.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/pages/file_browser_page.dart';
import 'package:quark/pages/login_page.dart';
import 'package:quark/pages/music_page.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/pages/slide_editor_page.dart';
import 'package:quark/pages/spreadsheet_editor_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/document_draft_store_memory.dart';
import 'package:quark/widgets/layout/connection_sheet_button.dart';
import 'package:quark/widgets/layout/theme_toggle_button.dart';
import 'package:quark/widgets/notifications/notifications_bell.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_chat.dart';
import '../support/fake_chat_alerts.dart';
import '../support/fake_chat_emoji.dart';
import '../support/fake_chat_rooms.dart';
import '../support/fake_events_channel.dart';
import '../support/fake_io_http.dart';
import '../support/fake_photos_quark.dart';
import '../support/geist.dart';
import '../support/platform_channels.dart';
import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// Logical viewports for iPhone Duo (@3x, iOS 27.1 SDK) plus phone and desktop
/// baselines (#6046).
const List<MapEntry<String, Size>> _duoAndBaselineViewports = [
  MapEntry('phone (390x844)', Size(390, 844)),
  MapEntry('duo outer portrait (466x678)', Size(466, 678)),
  MapEntry('duo outer landscape (678x466)', Size(678, 466)),
  MapEntry('duo inner portrait (669x951)', Size(669, 951)),
  MapEntry('duo inner landscape (951x669)', Size(951, 669)),
  MapEntry('desktop (1440x900)', Size(1440, 900)),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadGeist();
    mockSecureStorage();
  });

  final defaultDraftStore = documentDraftStore;

  setUp(() async {
    mockPhotoManager();
    documentDraftStore = MemoryDocumentDraftStore();
    EventsService.connectChannel = (_, {headers}) => FakeChannel(opened: false);
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('org.autobutler.quark/time_zone'),
          (_) async => 'America/Los_Angeles',
        );
    await AppSettings.instance.load();
    while (AppSettings.instance.hosts.isNotEmpty) {
      await AppSettings.instance.removeHost(
        AppSettings.instance.hosts.length - 1,
      );
    }
    await AppSettings.instance.addHost(
      HostEntry(name: 'Home', hostAddress: 'http://localhost:8080'),
    );
    await AppSettings.instance.setSessionToken('duo-session');
    await AppSettings.instance.setUsername('ada');
    AppSettings.instance.setApps(AppId.all);
    AppSettings.instance.isAdmin.value = true;
  });

  tearDown(() async {
    documentDraftStore = defaultDraftStore;
    EventsService.instance.stop();
    EventsService.connectChannel = connectLocalTrustWsDefault;
    StorageService.invalidateDeviceCache();
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    authStatusProbe = AuthService.checkStatus;
    AppSettings.instance.isAdmin.value = false;
    AppSettings.instance.clearApps();
    await AppSettings.instance.setSessionToken(null);
    while (AppSettings.instance.hosts.isNotEmpty) {
      await AppSettings.instance.removeHost(
        AppSettings.instance.hosts.length - 1,
      );
    }
  });

  /// Wraps [child] in the same [QuarkAppBarTrailing] controls as
  /// `AppBarTrailingHost` in `lib/main.dart`, so wide bars carry the theme
  /// toggle, connection indicator, running-jobs badge, and notifications bell,
  /// and compact bars carry the account button.
  Widget withAppBarTrailing(WidgetTester tester, Widget child) {
    final notifications = NotificationsController(
      listNotifications: () async => const NotificationList([
        AppNotification(type: NotificationType.backupDue, link: '/0'),
      ]),
      readDisabled: () async => {},
      saveEnabled: (_, _) async => {},
      events: () => const Stream<FileEvent>.empty(),
      session: () => ValueNotifier('duo-session'),
    )..start();
    addTearDown(notifications.dispose);
    return QuarkAppBarTrailing(
      actions: [
        const AppThemeToggle(),
        ConnectionSheetButton(mode: ConnectionMode.local, onNavigate: (_) {}),
        JobsBadge(runningCount: 2, onTap: () {}),
        NotificationsBell(controller: notifications, onNavigate: (_) {}),
      ],
      compact: QuarkAccountButton(showDot: true, onPressed: () {}),
      child: child,
    );
  }

  /// Verifies that the current frame has no layout exceptions, no clipped or
  /// crushed text, no crowded/scrolled-off top app bar actions, no squeezed
  /// editor or drill-down app bar title, and no off-screen bottom chrome.
  void expectCleanLayout(
    WidgetTester tester,
    Size size, {
    required String contextLabel,
    Finder? contentFinder,
    double minContentHeight = 80,
    List<Finder> bottomControls = const [],
  }) {
    expect(
      tester.takeException(),
      isNull,
      reason: '$contextLabel threw during layout at $size',
    );

    for (final paragraph
        in tester.allRenderObjects.whereType<RenderParagraph>()) {
      if (!paragraph.hasSize) continue;
      final needed = paragraph.getMaxIntrinsicHeight(paragraph.size.width);
      expect(
        paragraph.size.height,
        greaterThanOrEqualTo(needed - 0.5),
        reason:
            '$contextLabel at $size: "${paragraph.text.toPlainText()}" needs '
            '$needed tall (got ${paragraph.size.height})',
      );
      final text = paragraph.text.toPlainText().trim();
      if (text.isEmpty) continue;
      final fontSize = paragraph.text.style?.fontSize ?? 14;
      final naturalWidth = paragraph.getMaxIntrinsicWidth(double.infinity);
      final minWidth = math.min(fontSize / 2, naturalWidth);
      expect(
        paragraph.size.width,
        greaterThanOrEqualTo(minWidth - 0.5),
        reason:
            '$contextLabel at $size: "$text" squeezed to '
            '${paragraph.size.width}px wide',
      );
    }

    final appBars = find.byType(AppBar);
    if (appBars.evaluate().isNotEmpty) {
      final appBar = appBars.first;
      final barRect = tester.getRect(appBar);
      final topRowBottom = barRect.top + kToolbarHeight;

      // Brand button page label must stay whole and legible.
      final brandButtons = find.descendant(
        of: appBar,
        matching: find.byType(QuarkBrandButton),
      );
      if (brandButtons.evaluate().isNotEmpty) {
        final brandRect = tester.getRect(brandButtons.first);
        expect(
          brandRect.left >= -0.5 && brandRect.right <= size.width + 0.5,
          isTrue,
          reason: '$contextLabel at $size: brand button outside viewport',
        );
        final brandParagraphs = find.descendant(
          of: brandButtons.first,
          matching: find.byType(RichText),
        );
        for (final element in brandParagraphs.evaluate()) {
          final renderObject = element.renderObject;
          if (renderObject is RenderParagraph &&
              renderObject.text.toPlainText().trim().isNotEmpty) {
            expect(
              renderObject.didExceedMaxLines,
              isFalse,
              reason:
                  '$contextLabel at $size: brand label '
                  '"${renderObject.text.toPlainText()}" truncated',
            );
          }
        }
      }

      // Top app bar actions must fit without hiding behind a horizontal scroll
      // on touch screens.
      for (final scroller
          in find
              .descendant(
                of: appBar,
                matching: find.byType(QuarkToolbarScroller),
              )
              .evaluate()) {
        final scrollerFinder = find.byWidget(scroller.widget);
        final scrollerRect = tester.getRect(scrollerFinder);
        if (scrollerRect.top >= topRowBottom - 0.5) continue;
        final scrollableFinder = find.descendant(
          of: scrollerFinder,
          matching: find.byType(Scrollable),
        );
        for (final scrollable in scrollableFinder.evaluate()) {
          final state =
              (scrollable as StatefulElement).state as ScrollableState;
          expect(
            state.position.maxScrollExtent,
            lessThanOrEqualTo(0.5),
            reason:
                '$contextLabel at $size: top app bar actions overflowed by '
                '${state.position.maxScrollExtent}px into hidden sideways '
                'scroll',
          );
        }
      }

      // Drill-down / editor titles must keep legible room and never collide
      // with actions.
      for (final titleKey in const [
        ValueKey('editor_bar_title'),
        ValueKey('doc_rename_title'),
        ValueKey('sheet_rename_title'),
      ]) {
        final titleFinder = find.descendant(
          of: appBar,
          matching: find.byKey(titleKey),
        );
        if (titleFinder.evaluate().isNotEmpty) {
          final titleRect = tester.getRect(titleFinder.first);
          expect(
            titleRect.width,
            greaterThanOrEqualTo(72),
            reason:
                '$contextLabel at $size: $titleKey squeezed to '
                '${titleRect.width}px wide',
          );
          expect(
            titleRect.right,
            lessThanOrEqualTo(size.width + 0.5),
            reason: '$contextLabel at $size: $titleKey extends past bar',
          );
        }
      }

      // Every bar button inside the AppBar must sit wholly within [0, width].
      for (final buttonType in [
        find.descendant(of: appBar, matching: find.byType(QuarkBarIconButton)),
        find.descendant(of: appBar, matching: find.byType(QuarkBarChip)),
      ]) {
        for (final element in buttonType.evaluate()) {
          final rect = tester.getRect(find.byWidget(element.widget));
          expect(
            rect.left >= -0.5 && rect.right <= size.width + 0.5,
            isTrue,
            reason:
                '$contextLabel at $size: bar control ${element.widget.key} '
                'clipped outside viewport: $rect',
          );
        }
      }
    }

    // Second row (`QuarkAppBarBottom`) lead keeps readable room.
    final bottoms = find.byType(QuarkAppBarBottom);
    if (bottoms.evaluate().isNotEmpty) {
      final bottomWidget = tester.widget<QuarkAppBarBottom>(bottoms.first);
      final leadRect = tester.getRect(find.byWidget(bottomWidget.lead));
      expect(
        leadRect.width,
        greaterThanOrEqualTo(64),
        reason:
            '$contextLabel at $size: QuarkAppBarBottom lead squeezed to '
            '${leadRect.width}px wide',
      );
    }

    if (contentFinder != null) {
      expect(
        contentFinder,
        findsAtLeastNWidgets(1),
        reason: '$contextLabel at $size: primary content missing',
      );
      final rect = tester.getRect(contentFinder.first);
      expect(
        rect.height,
        greaterThanOrEqualTo(minContentHeight),
        reason:
            '$contextLabel at $size: primary content crushed to '
            '${rect.height}px tall',
      );
    }

    for (final control in bottomControls) {
      expect(
        control,
        findsOneWidget,
        reason: '$contextLabel at $size: bottom control $control missing',
      );
      final rect = tester.getRect(control);
      expect(
        rect.top >= -0.5 &&
            rect.bottom <= size.height + 0.5 &&
            rect.left >= -0.5 &&
            rect.right <= size.width + 0.5 &&
            rect.height > 0,
        isTrue,
        reason:
            '$contextLabel at $size: bottom control $control out of bounds: '
            '$rect',
      );
    }
  }

  for (final MapEntry(key: vpName, value: size) in _duoAndBaselineViewports) {
    group('Photos at $vpName', () {
      testWidgets(
        'populated library, album, and selection mode lay out cleanly',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final quark = FakePhotosQuark(total: 12);
          quark.deviceAssets = const [];
          quark.takenOf = (i) => 1765000000 - i * 86400;
          quark.devices = [fakeStorageDevice('sd1'), fakeStorageDevice('sd2')];
          quark.albums.add(fakePhotoAlbum(10, 'Summer Vacation', count: 4));
          quark.albumFiles[10] = [
            'camera/0.jpg',
            'camera/1.jpg',
            'camera/2.jpg',
            'camera/3.jpg',
          ];
          final controller = quark.controller();
          final deleted = RecentlyDeletedController(
            listDevices: () async => quark.devices,
            listPhotos: (_) async => const [],
          );
          final tags = PhotoTagsController(listTags: () async => const []);
          final comments = PhotoCommentSummariesController(
            loadSummaries: (_) async => const {},
            events: const Stream<FileEvent>.empty(),
          );
          final lookBack = LookBackController(
            getLookBack: () async =>
                const LookBackResponse(enabled: false, photos: []),
            getEnabled: () async => false,
            saveEnabled: (_) async {},
          );

          setViewport(tester, size);
          final router = GoRouter(
            initialLocation: AppRoutes.photos,
            routes: [
              GoRoute(
                path: AppRoutes.photos,
                builder: (_, state) => PhotosPage(
                  album: state.uri.queryParameters[AppRoutes.photosAlbumParam],
                  controller: controller,
                  recentlyDeleted: deleted,
                  photoTags: tags,
                  photoComments: comments,
                  lookBack: lookBack,
                ),
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            MaterialApp.router(
              theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
              routerConfig: router,
              builder: (_, child) => withAppBarTrailing(tester, child!),
            ),
          );
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }

          expectCleanLayout(
            tester,
            size,
            contextLabel: 'Photos library',
            contentFinder: find.byType(CustomScrollView),
            bottomControls: [
              if (size.width < QuarkAppBar.compactBreakpoint)
                find.byKey(const ValueKey('photos_upload_fab')),
            ],
          );

          // Open user album ("Summer Vacation") where Share album, Guest upload,
          // Add photos, Select, Slideshow, Filter and Sort all join the bar.
          router.go('${AppRoutes.photos}?album=Summer%20Vacation');
          for (var i = 0; i < 4; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          expectCleanLayout(
            tester,
            size,
            contextLabel: 'Photos album',
            contentFinder: find.byType(CustomScrollView),
          );

          // Enter selection mode (FileSelectionBar + PhotoSelectionBar).
          controller.enterSelectionMode();
          controller.toggleSelection(controller.photos.first.id);
          await tester.pump();
          expectCleanLayout(
            tester,
            size,
            contextLabel: 'Photos selection',
            contentFinder: find.byType(CustomScrollView),
            bottomControls: [find.byType(PhotoSelectionBar)],
          );
        },
      );
    });

    group('Files at $vpName', () {
      testWidgets('populated folder, search, and selection lay out cleanly', (
        tester,
      ) async {
        final ioQuark = FakeIoQuark((method, url) async {
          if (url.path.endsWith('$apiBasePath/storage/devices/status') ||
              url.path.endsWith('$apiBasePath/storage/devices')) {
            return (
              status: 200,
              body: jsonEncode({
                'devices': [
                  {
                    'name': 'Internal',
                    'devicePath': '/dev/mmcblk0p2',
                    'mountPoint': '/mnt/internal',
                    'fileSystem': 'ext4',
                    'totalBytes': 100000000,
                    'usedBytes': 40000000,
                    'availableBytes': 60000000,
                    'isInternal': true,
                    'isEnabled': true,
                    'usbInfo': {'serial': ''},
                  },
                  {
                    'name': 'Backup USB',
                    'devicePath': '/dev/sda1',
                    'mountPoint': '/mnt/usb',
                    'fileSystem': 'ext4',
                    'totalBytes': 200000000,
                    'usedBytes': 50000000,
                    'availableBytes': 150000000,
                    'isInternal': false,
                    'isEnabled': true,
                    'usbInfo': {'serial': 'USB1'},
                  },
                ],
              }),
            );
          }
          if (url.path.endsWith('$apiBasePath/files/shared-roots')) {
            return (status: 200, body: jsonEncode({'roots': <Object>[]}));
          }
          if (url.path.endsWith('$apiBasePath/health')) {
            return (status: 200, body: jsonEncode({'status': 'healthy'}));
          }
          if (url.path.endsWith('$apiBasePath/files/stat')) {
            return (
              status: 200,
              body: jsonEncode({
                'isDir': true,
                'fileType': 'folder',
                'name': 'quarterly',
              }),
            );
          }
          if (url.path.endsWith('$apiBasePath/files')) {
            return (
              status: 200,
              body: jsonEncode([
                {
                  'name': 'notes.txt',
                  'size': 120,
                  'isDir': false,
                  'dirPath': 'work/quarterly/notes.txt',
                  'fileType': 'txt',
                },
                {
                  'name': 'archive',
                  'size': 0,
                  'isDir': true,
                  'dirPath': 'work/quarterly/archive/',
                  'fileType': 'folder',
                },
              ]),
            );
          }
          return (status: 200, body: '[]');
        });

        await HttpOverrides.runZoned(() async {
          resetSharedHttpClient();
          setViewport(tester, size);
          final router = GoRouter(
            initialLocation: '${AppRoutes.files}/work/quarterly',
            routes: [
              GoRoute(
                path: AppRoutes.files,
                builder: (_, _) => const FileBrowserPage(),
                routes: [
                  GoRoute(
                    path: ':path(.*)',
                    builder: (_, state) => FileBrowserPage(
                      initialPath: state.pathParameters['path'],
                    ),
                  ),
                ],
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            MaterialApp.router(
              theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
              routerConfig: router,
              builder: (_, child) => withAppBarTrailing(tester, child!),
            ),
          );
          await tester.pumpAndSettle();

          expectCleanLayout(
            tester,
            size,
            contextLabel: 'Files folder',
            bottomControls: [
              find.byKey(const ValueKey('files_create_fab')),
            ].where((f) => f.evaluate().isNotEmpty).toList(),
          );

          // Open search mode.
          await tester.tap(find.byKey(const ValueKey('file_top_bar_search')));
          await tester.pumpAndSettle();
          expectCleanLayout(tester, size, contextLabel: 'Files search');

          await tester.tap(find.byTooltip('Close search'));
          await tester.pumpAndSettle();

          // Open selection mode.
          await tester.tap(find.byKey(const ValueKey('file_top_bar_select')));
          await tester.pump();
          expectCleanLayout(tester, size, contextLabel: 'Files selection');

          await tester.pump(const Duration(seconds: 1));
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }, createHttpClient: ioQuark.createHttpClient);
      });
    });

    group('Calendar at $vpName', () {
      testWidgets('week, month, and upcoming views lay out cleanly', (
        tester,
      ) async {
        // August 2026 spans 6 week rows (Jul 26 – Sep 5), exercising the tightest
        // vertical month grid at 466pt height.
        final aug = DateTime(2026, 8, 15, 12);
        final augDay = CalendarDates.dateOnly(aug);
        String augAt(int hour) => DateTime(
          augDay.year,
          augDay.month,
          augDay.day,
          hour,
        ).toUtc().toIso8601String();

        var includeEvents = true;
        resetSharedHttpClient();
        sharedHttpClientFactory = () => MockClient((request) async {
          final path = request.url.path;
          if (path == '$apiBasePath/calendar/people') {
            return http.Response(
              jsonEncode({
                'people': [
                  {'id': 1, 'username': 'ada', 'colorIndex': 0},
                  {'id': 2, 'username': 'sam', 'colorIndex': 2},
                ],
              }),
              200,
            );
          }
          if (path == '$apiBasePath/calendar/events') {
            return http.Response(
              jsonEncode({
                'events': [
                  if (includeEvents)
                    {
                      'owner': 'ada',
                      'mine': true,
                      'private': false,
                      'id': 1,
                      'calendarId': 1,
                      'title': 'Dentist appointment',
                      'notes': '',
                      'location': 'Main St',
                      'start': augAt(10),
                      'end': augAt(11),
                      'allDay': false,
                      'timeZone': '',
                      'repeat': 'none',
                      'reminderMinutes': null,
                      'colorIndex': 0,
                    },
                ],
              }),
              200,
            );
          }
          if (path == '$apiBasePath/calendar/followed') {
            return http.Response('[]', 200);
          }
          if (path == '$apiBasePath/calendar/holidays') {
            return http.Response(
              jsonEncode({
                'available': false,
                'enabled': false,
                'showHolidays': true,
                'countries': <Object>[],
                'holidays': <Object>[],
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        });

        setViewport(tester, size);
        final router = GoRouter(
          initialLocation: AppRoutes.calendarView(
            CalendarView.month,
            date: augDay,
          ),
          routes: [
            ...tabbedRoutes<CalendarView>(
              path: AppRoutes.calendar,
              tabs: CalendarView.values,
              keepQuery: true,
              initialTab: (_) => CalendarView.week,
              builder: (view, onSelect) => CalendarPage(
                view: view,
                onViewSelected: onSelect,
                clock: () => aug,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          MaterialApp.router(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            routerConfig: router,
            builder: (_, child) => withAppBarTrailing(tester, child!),
          ),
        );
        await tester.pumpAndSettle();

        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Calendar month (populated 6-row)',
          contentFinder: find.byType(CalendarMonthView),
        );

        includeEvents = false;
        router.go(
          AppRoutes.calendarView(
            CalendarView.month,
            date: DateTime(2025, 11, 15),
          ),
        );
        await tester.pumpAndSettle();
        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Calendar month (empty 6-row)',
          contentFinder: find.byType(CalendarMonthView),
        );

        includeEvents = true;
        router.go(AppRoutes.calendarView(CalendarView.week, date: augDay));
        await tester.pumpAndSettle();
        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Calendar week',
          contentFinder: find.byType(CalendarTimeGrid),
        );

        router.go(AppRoutes.calendarView(CalendarView.upcoming, date: augDay));
        await tester.pumpAndSettle();
        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Calendar upcoming',
          contentFinder: find.byType(CalendarUpcomingList),
        );
      });
    });

    group('Chat at $vpName', () {
      testWidgets(
        'open channel with room controls and channel list lay out cleanly',
        (tester) async {
          ChatController.clearSessionDrafts();
          addTearDown(ChatController.clearSessionDrafts);
          setViewport(tester, size);
          final fake = FakeChat();
          final alerts = FakeChatAlerts();
          final emoji = FakeChatEmoji();
          final rooms = FakeChatRooms();
          addTearDown(rooms.dispose);

          Page<void> chatPage(BuildContext context, GoRouterState state) =>
              MaterialPage<void>(
                key: ChatPage.pageKey,
                child: ChatPage(
                  channelId: state.pathParameters['channelId'],
                  branchId:
                      state.uri.queryParameters[AppRoutes.chatBranchParam],
                  controller: fake.controller,
                  alerts: alerts.controller,
                  emoji: emoji.controller,
                  rooms: rooms,
                ),
              );
          final router = GoRouter(
            initialLocation: '/chat/general',
            routes: [
              GoRoute(path: AppRoutes.chat, pageBuilder: chatPage),
              GoRoute(
                path: '${AppRoutes.chat}/:channelId',
                pageBuilder: chatPage,
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            MaterialApp.router(
              theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
              routerConfig: router,
              builder: (_, child) => withAppBarTrailing(tester, child!),
            ),
          );
          await tester.pumpAndSettle();

          expectCleanLayout(
            tester,
            size,
            contextLabel: 'Chat channel',
            contentFinder: find.byType(QuarkMessageList),
            minContentHeight: 64,
            bottomControls: [find.byType(QuarkMessageComposer)],
          );

          if (size.width < QuarkChatLayout.collapseBreakpoint) {
            router.go(AppRoutes.chat);
            await tester.pumpAndSettle();
            expectCleanLayout(
              tester,
              size,
              contextLabel: 'Chat channel list',
              contentFinder: find.byType(QuarkChannelList),
            );
          }
        },
      );
    });

    group('Music at $vpName', () {
      testWidgets('populated tabs and empty library lay out cleanly', (
        tester,
      ) async {
        const track = MusicTrack(
          relPath: 'Music/Kind of Blue/01 So What.flac',
          title: 'So What',
          artist: 'Miles Davis',
          albumArtist: 'Miles Davis',
          album: 'Kind of Blue',
          albumKey: 'kob',
          genre: 'Jazz',
          durationMs: 562000,
        );
        final controller = MusicController(
          listTracks: ({albumKey, artist, genre}) async => const [track],
          listAlbums: ({artist}) async => const [
            MusicAlbum(
              key: 'kob',
              title: 'Kind of Blue',
              albumArtist: 'Miles Davis',
              trackCount: 1,
              year: 1959,
            ),
          ],
          listArtists: () async => const [
            MusicArtist(name: 'Miles Davis', albumCount: 1, trackCount: 1),
          ],
          listGenres: () async => const [
            MusicGenre(name: 'Jazz', trackCount: 1),
          ],
          listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
              const [MusicHistoryEntry(track: track, playCount: 3)],
          listPlaylists: () async => const [
            MusicPlaylistSummary(name: 'Favorites', trackCount: 1),
          ],
          status: () async => const MusicStatus(trackCount: 1),
          search: (_) async => const [],
          rescan: () async {},
          events: const Stream<FileEvent>.empty(),
        );
        addTearDown(controller.dispose);

        setViewport(tester, size);
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            builder: (_, child) => withAppBarTrailing(tester, child!),
            home: MusicPage(controller: controller, onTabSelected: (_) {}),
          ),
        );
        await tester.pumpAndSettle();

        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Music populated',
          contentFinder: find.byType(QuarkTabView),
        );

        // Empty state with Scan button at short heights.
        final emptyController = MusicController(
          listTracks: ({albumKey, artist, genre}) async => const [],
          listAlbums: ({artist}) async => const [],
          listArtists: () async => const [],
          listGenres: () async => const [],
          listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
              const [],
          listPlaylists: () async => const [],
          status: () async => const MusicStatus(trackCount: 0),
          search: (_) async => const [],
          rescan: () async {},
          events: const Stream<FileEvent>.empty(),
        );
        addTearDown(emptyController.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            builder: (_, child) => withAppBarTrailing(tester, child!),
            home: MusicPage(controller: emptyController, onTabSelected: (_) {}),
          ),
        );
        await tester.pumpAndSettle();
        expectCleanLayout(tester, size, contextLabel: 'Music empty');
      });
    });

    group('Books at $vpName', () {
      testWidgets(
        'populated library, selection, and empty state lay out cleanly',
        (tester) async {
          final book1 = Book(
            path: 'Books/odyssey.epub',
            fileName: 'odyssey.epub',
            title: 'The Odyssey',
            authors: const ['Homer'],
            format: 'epub',
            type: 'ebook',
            progress: 0.4,
            lastRead: DateTime(2026, 12, 10),
          );
          final collections = BookCollectionsController(
            listCollections: () async => const [
              BookCollection(id: 1, name: 'Fantasy', bookCount: 1),
            ],
            createCollection: (name) async =>
                BookCollection(id: 2, name: name, bookCount: 0),
            listCollectionBooks: (_) async => [book1],
            addToCollection: (_, _) async =>
                const BookCollection(id: 1, name: 'Fantasy', bookCount: 1),
            removeFromCollection: (_, _) async =>
                const BookCollection(id: 1, name: 'Fantasy', bookCount: 0),
          );
          addTearDown(collections.dispose);
          final notes = BookNotesController(
            listMarkedBooks: () async => const [],
          );
          addTearDown(notes.dispose);
          final insights = ReadingInsightsController(
            now: () => DateTime(2026, 12, 16, 12),
            loadStats: ({required from, required to}) async =>
                const ReadingStats(),
            loadKeepHistory: () async => true,
            saveKeepHistory: (_) async {},
            loadGoals: () async => const ReadingGoals(),
            saveGoals: (g) async => g,
            clearHistory: () async {},
          );
          addTearDown(insights.dispose);
          final booksController = BooksController(
            listBooks: (_, _) async => [book1],
            listRecent: () async => [
              RecentReading(
                relPath: book1.path,
                name: book1.title,
                progress: 0.4,
                updatedAt: DateTime(2026, 12, 10),
              ),
            ],
            listAuthors: () async => const [
              BookGroup(name: 'Homer', bookCount: 1),
            ],
            listSeries: () async => const [
              BookGroup(name: 'Classics', bookCount: 1),
            ],
            listDrives: () async => [
              fakeStorageDevice('internal'),
              fakeStorageDevice('usb1'),
            ],
            setFinished: (_, {required finished}) async {},
            getDetails: (_) async => null,
            getEdit: (_) async =>
                const BookEdit(current: BookEditValue(), own: BookEditValue()),
            saveEdit: (_, _) async =>
                const BookEdit(current: BookEditValue(), own: BookEditValue()),
            dropEdit: (_) async =>
                const BookEdit(current: BookEditValue(), own: BookEditValue()),
            saveCover: (_, _) async =>
                const BookEdit(current: BookEditValue(), own: BookEditValue()),
            dropCover: (_) async =>
                const BookEdit(current: BookEditValue(), own: BookEditValue()),
          );
          addTearDown(booksController.dispose);

          setViewport(tester, size);
          await tester.pumpWidget(
            MaterialApp(
              theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
              builder: (_, child) => withAppBarTrailing(tester, child!),
              home: BooksPage(
                controller: booksController,
                collections: collections,
                notes: notes,
                insights: insights,
                events: const Stream<FileEvent>.empty(),
                onTabSelected: (_) {},
              ),
            ),
          );
          await tester.pumpAndSettle();

          expectCleanLayout(
            tester,
            size,
            contextLabel: 'Books populated',
            contentFinder: find.byType(BooksBody),
            minContentHeight: 64,
            bottomControls: [
              if (size.width < QuarkAppBar.compactBreakpoint)
                find.byKey(const ValueKey('books_add')),
            ],
          );

          // Selection mode (`FileSelectionBar` + `Add to collection`).
          booksController.startSelecting();
          await tester.pump();
          expectCleanLayout(
            tester,
            size,
            contextLabel: 'Books selection',
            contentFinder: find.byType(BooksBody),
            minContentHeight: 64,
          );
        },
      );
    });

    group('Settings at $vpName', () {
      testWidgets('hub root and appearance section lay out cleanly', (
        tester,
      ) async {
        resetSharedHttpClient();
        sharedHttpClientFactory = () =>
            MockClient((_) async => http.Response('{}', 404));
        setViewport(tester, size);
        final router = GoRouter(
          initialLocation: AppRoutes.settings,
          routes: settingsRoutes,
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          MaterialApp.router(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            routerConfig: router,
            builder: (_, child) => withAppBarTrailing(tester, child!),
          ),
        );
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Settings hub',
          contentFinder: find.byType(QuarkSettingsHub),
        );

        router.go(AppRoutes.settingsTab(SettingsTab.appearance));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Settings appearance',
          contentFinder: find.byKey(
            const ValueKey('settings_hub_content_appearance'),
          ),
        );
      });
    });

    group('Document editor at $vpName', () {
      testWidgets('read-only and editing with find bar lay out cleanly', (
        tester,
      ) async {
        resetSharedHttpClient();
        sharedHttpClientFactory = () => MockClient((request) async {
          if (request.url.path.endsWith('/download')) {
            return http.Response(
              jsonEncode({
                'ops': [
                  {'insert': 'Quarterly planning notes\n'},
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        });
        setViewport(tester, size);
        final router = GoRouter(
          initialLocation: '/docs/Quarterly-planning-notes.qdoc',
          routes: [
            GoRoute(
              path: '/docs/:path(.*)',
              builder: (_, state) =>
                  DocumentEditorPage(filePath: state.pathParameters['path']!),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          MaterialApp.router(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            localizationsDelegates:
                FlutterQuillLocalizations.localizationsDelegates,
            routerConfig: router,
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Document editor read-only',
          contentFinder: find.byType(QuillEditor),
        );

        // Enter edit mode and open the find bar so every toolbar and bar chip
        // is active simultaneously.
        if (find
            .byKey(const ValueKey('document_editor_edit'))
            .evaluate()
            .isNotEmpty) {
          await tester.tap(find.byKey(const ValueKey('document_editor_edit')));
        } else {
          await tester.tap(find.byType(QuillEditor));
        }
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 300));
        }

        // Type into the document so Save appears beside Done, Share, Auto-save,
        // Find, and More.
        final quill = tester.widget<QuillEditor>(find.byType(QuillEditor));
        quill.controller.document.insert(0, 'Edited ');
        await tester.pump(const Duration(milliseconds: 400));

        await tester.tap(find.byKey(const ValueKey('document_editor_find')));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Document editor editing + find',
          contentFinder: find.byType(QuillEditor),
          minContentHeight: 64,
        );

        // Simulate on-screen keyboard opening (~190pt in landscape, ~260pt in
        // portrait) and verify the editor surface keeps usable typing height.
        final keyboardHeight = size.height < 500 ? 190.0 : 260.0;
        tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
        addTearDown(tester.view.resetViewInsets);
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Document editor editing + find + keyboard',
          contentFinder: find.byType(QuillEditor),
          minContentHeight: 48,
        );
        tester.view.resetViewInsets();
        await tester.pump();
        // Let any scheduled autosave / word-count timers fire cleanly.
        await tester.pump(const Duration(seconds: 3));
      });
    });

    group('Spreadsheet editor at $vpName', () {
      testWidgets('multi-tab sheet lays out cleanly', (tester) async {
        resetSharedHttpClient();
        sharedHttpClientFactory = () => MockClient((request) async {
          if (request.url.path.endsWith('/download')) {
            return http.Response(
              jsonEncode({
                'tabs': [
                  {
                    'name': 'Q1 Budget',
                    'data': {
                      'rows': [
                        ['Item', 'Cost'],
                        ['Hosting', '42'],
                      ],
                    },
                  },
                  {
                    'name': 'Q2 Forecast',
                    'data': {
                      'rows': [
                        ['Item', 'Cost'],
                      ],
                    },
                  },
                ],
              }),
              200,
            );
          }
          return http.Response('[]', 200);
        });
        setViewport(tester, size);
        final router = GoRouter(
          initialLocation: '/sheets/Household-budget.qsheet',
          routes: [
            GoRoute(
              path: '/sheets/:path(.*)',
              builder: (_, state) => SpreadsheetEditorPage(
                filePath: state.pathParameters['path']!,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          MaterialApp.router(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            routerConfig: router,
          ),
        );
        await tester.pumpAndSettle();

        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Spreadsheet editor',
          contentFinder: find.byType(DataSheet),
          minContentHeight: 80,
          bottomControls: [find.byType(SheetTabStrip)],
        );

        // With software keyboard open, cells remain visible and tab strip stays
        // in bounds.
        final keyboardHeight = size.height < 500 ? 190.0 : 260.0;
        tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Spreadsheet editor + keyboard',
          contentFinder: find.byType(DataSheet),
          minContentHeight: 64,
          bottomControls: [find.byType(SheetTabStrip)],
        );
        tester.view.resetViewInsets();
        await tester.pump();
      });
    });

    group('Slide editor at $vpName', () {
      testWidgets('multi-slide presentation lays out cleanly', (tester) async {
        final controller = SlideEditorController(
          filePath: 'talks/Quarterly-review.qslide',
          loadPresentation: (_, {serial}) async => Presentation(
            title: 'Quarterly review',
            slides: [
              for (var i = 1; i <= 3; i++)
                Slide(
                  id: 's$i',
                  elements: [
                    TextBox(
                      id: 't$i',
                      frame: ElementFrame(
                        x: 100,
                        y: 100,
                        width: 1700,
                        height: 300,
                      ),
                      paragraphs: [TextParagraph.plain('Slide $i')],
                    ),
                  ],
                ),
            ],
          ),
          savePresentation: (_, _, {serial}) async {},
        );
        addTearDown(controller.dispose);
        setViewport(tester, size);
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            home: SlideEditorPage(
              filePath: 'talks/Quarterly-review.qslide',
              controller: controller,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Slide editor',
          contentFinder: find.byKey(const ValueKey('slide_editor_stage')),
          minContentHeight: 80,
        );

        // Select an element so contextual toolbar actions and properties pane
        // populate alongside the stage.
        controller.selectElements(const {'t1'});
        await tester.pumpAndSettle();
        expectCleanLayout(
          tester,
          size,
          contextLabel: 'Slide editor element selected',
          contentFinder: find.byKey(const ValueKey('slide_editor_stage')),
          minContentHeight: 80,
        );
      });
    });

    group('Login at $vpName', () {
      testWidgets(
        'sign-in form, expanded host list, and bottom links are reachable',
        (tester) async {
          authStatusProbe = () async => const AuthStatus(setupComplete: false);
          setViewport(tester, size);
          await tester.pumpWidget(
            MaterialApp(
              theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
              home: LoginPage(
                onLoginSuccess: () {},
                notice: 'Your session ended. Sign in again to carry on.',
                offersDemo: true,
                checkStatus: () async => const AuthStatus(
                  setupComplete: false,
                  accessRequestsEnabled: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expectCleanLayout(tester, size, contextLabel: 'Login shut');

          // Expand inline host management and verify every bottom control
          // remains reachable by scrolling, even at 466pt height.
          await tester.ensureVisible(find.text('Change'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Change'));
          await tester.pumpAndSettle();
          expectCleanLayout(tester, size, contextLabel: 'Login hosts open');

          for (final bottomTarget in [
            find.byKey(const ValueKey('login_submit')),
            find.text('Forgot password?'),
            find.byKey(const ValueKey('login_set_up_quark')),
            find.text('Try demo'),
          ]) {
            await tester.ensureVisible(bottomTarget);
            await tester.pumpAndSettle();
            final rect = tester.getRect(bottomTarget);
            expect(
              rect.top >= -0.5 && rect.bottom <= size.height + 0.5,
              isTrue,
              reason:
                  'Login at $size: $bottomTarget unreachable after scroll ($rect)',
            );
          }
        },
      );
    });
  }
}
