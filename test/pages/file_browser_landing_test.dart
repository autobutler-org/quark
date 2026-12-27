import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_browser_cache.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/pages/file_browser_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/file_browser_landing_config.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/listing_snapshot_store.dart';
import 'package:quark/widgets/file_browser/folder_route_error_state.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';
import '../support/auth_salt.dart';
import '../support/fake_io_http.dart';
import '../support/pump.dart';
import '../support/secure_storage.dart';

FakeIoQuark _pdfListingQuark() => FakeIoQuark((method, url) async {
  if (url.path.endsWith('$apiBasePath/files/stat')) {
    final path = url.queryParameters['filePath'] ?? '';
    return (
      status: 200,
      body: jsonEncode({
        'isDir': false,
        'fileType': 'pdf',
        'name': path.split('/').last,
      }),
    );
  }
  if (url.path.endsWith('$apiBasePath/files')) {
    return (
      status: 200,
      body: jsonEncode([
        for (var i = 0; i < 40; i++)
          {
            'name': 'file$i.pdf',
            'size': 12,
            'isDir': false,
            'dirPath': '/file$i.pdf',
            'fileType': 'pdf',
          },
      ]),
    );
  }
  return (status: 200, body: '[]');
});

FakeIoQuark _qdocListingQuark() => FakeIoQuark((method, url) async {
  if (url.path.endsWith('$apiBasePath/files/stat')) {
    final path = url.queryParameters['filePath'] ?? '';
    final isFile = path.endsWith('.qdoc');
    return (
      status: 200,
      body: jsonEncode({
        'isDir': !isFile,
        'fileType': isFile ? 'qdoc' : 'folder',
        'name': path.split('/').last,
      }),
    );
  }
  if (url.path.endsWith('$apiBasePath/files')) {
    return (
      status: 200,
      body: jsonEncode([
        for (var i = 0; i < 40; i++)
          {
            'name': 'doc$i.qdoc',
            'size': 12,
            'isDir': false,
            'dirPath': '/doc$i.qdoc',
            'fileType': 'qdoc',
          },
      ]),
    );
  }
  return (status: 200, body: '[]');
});

FakeIoQuark _snapshotAnswering({String listing = '[]'}) => FakeIoQuark(
  (method, url) async => (
    status: 200,
    body: url.path.endsWith('$apiBasePath/files')
        ? listing
        : url.path.endsWith('$apiBasePath/access/mine')
        ? '{"items":[]}'
        : url.path.endsWith('$apiBasePath/storage/devices/status')
        ? '{"devices":[]}'
        : '[]',
  ),
);

/// The disk a cold launch reads: one snapshot, handed over when the test
/// says the read is done.
class _SlowDisk implements ListingSnapshotStore {
  _SlowDisk(this.snapshot);

  final Object? snapshot;
  final Completer<void> readDone = Completer<void>.sync();
  final Map<String, Object?> written = {};

  @override
  Future<Object?> read(String name, {required String scope}) async {
    if (!readDone.isCompleted) await readDone.future;
    return name == 'files' ? snapshot : null;
  }

  @override
  Future<void> write(
    String name,
    Object? data, {
    required String scope,
  }) async => written[name] = data;

  @override
  Future<void> delete(String name) async => written.remove(name);

  @override
  Future<void> clear() async => written.clear();
}

FileNode _snapshotFile(String name) => FileNode(
  name: name,
  size: 2048,
  isDir: false,
  deviceName: 'Attic',
  devicePath: '/mnt/attic',
  deviceSerial: 'ATTIC1',
  dirPath: 'users/alice/$name',
);

FakeIoQuark _healthQuark(List<Future<String>> readings) {
  var served = 0;
  return FakeIoQuark(
    (method, url) async => (
      status: 200,
      body: url.path.endsWith('$apiBasePath/health')
          ? readings[served++]
          : Future.value('[]'),
    ),
  );
}

String _healthReading(int usedGiB) => jsonEncode({
  'diskPercent': usedGiB,
  'diskUsedBytes': usedGiB << 30,
  'diskTotalBytes': 100 << 30,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Loaded outside the fake clock, so setup can derive its keys.
  setUpAll(ChatCrypto.load);
  setUpAll(mockSecureStorage);

  setUp(() async {
    await useTestAppSettings(
      hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
      mockStorage: false,
    );
  });

  // The shared client is built once and kept (#1782), so a client built inside
  // one test's HttpOverrides zone would answer the next test's requests too.
  tearDown(resetSharedHttpClient);

  group('create fab restore', () {
    bool fabVisible(WidgetTester tester) =>
        tester.widget<QuarkCreateFab>(find.byType(QuarkCreateFab)).visible;

    testWidgets('the create FAB comes back after a pushed viewer pops', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        await pumpApp(
          tester,
          const FileBrowserPage(initialPath: '/'),
          size: const Size(600, 900),
          brightness: Brightness.light,
          settle: true,
        );

        expect(fabVisible(tester), isTrue, reason: 'FAB starts visible');

        await tester.drag(find.text('file0.pdf'), const Offset(0, -200));
        await tester.pumpAndSettle();
        expect(fabVisible(tester), isFalse, reason: 'scrolling down hides it');

        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(builder: (_) => const Scaffold()),
          ),
        );
        await tester.pumpAndSettle();
        navigator.pop();
        await tester.pumpAndSettle();

        expect(fabVisible(tester), isTrue, reason: 'back on the list (#1811)');
      }, createHttpClient: _pdfListingQuark().createHttpClient);
    });

    // #1812: Files builds its own Scaffold, so it mirrors by reading the scope
    // itself rather than through QuarkPageScaffold.
    for (final leftHanded in [false, true]) {
      testWidgets('left-handed $leftHanded puts the create FAB and the drawer '
          'on the matching edges', (tester) async {
        const size = Size(360, 640);

        await HttpOverrides.runZoned(() async {
          await pumpApp(
            tester,
            QuarkHandedness(
              leftHanded: leftHanded,
              child: const FileBrowserPage(initialPath: '/'),
            ),
            size: size,
            brightness: Brightness.light,
            settle: true,
          );

          final fab = tester.getCenter(find.byType(QuarkCreateFab)).dx;
          final brand = tester
              .getCenter(find.byKey(const ValueKey('brand_button')))
              .dx;
          expect(fab < size.width / 2, leftHanded, reason: 'FAB at $fab');
          expect(brand > size.width / 2, leftHanded, reason: 'brand at $brand');

          await tester.tap(find.byKey(const ValueKey('brand_button')));
          await tester.pumpAndSettle();

          final drawer = tester.getRect(find.byType(AppDrawer));
          expect(
            leftHanded ? drawer.right : drawer.left,
            leftHanded ? size.width : 0,
          );
          expect(tester.takeException(), isNull);
        }, createHttpClient: _pdfListingQuark().createHttpClient);
      });
    }
  });

  group('create fab route', () {
    bool fabVisible(WidgetTester tester) =>
        tester.widget<QuarkCreateFab>(find.byType(QuarkCreateFab)).visible;

    List<RouteBase> routes() => [
      GoRoute(
        path: AppRoutes.files,
        builder: (_, _) => const FileBrowserPage(),
        routes: [
          GoRoute(
            path: ':path(.*)',
            builder: (_, state) =>
                FileBrowserPage(initialPath: state.pathParameters['path']),
          ),
        ],
      ),
      GoRoute(
        path: '${AppRoutes.docs}/:path(.*)',
        builder: (_, state) =>
            Text('doc editor ${state.pathParameters['path']}'),
      ),
    ];

    String location(GoRouter router) => router.state.uri.toString();

    testWidgets('the create FAB comes back after a routed qdoc open', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        final router = await pumpRouted(
          tester,
          size: const Size(600, 900),
          brightness: Brightness.light,
          initialLocation: AppRoutes.files,
          routes: routes(),
        );
        expect(fabVisible(tester), isTrue, reason: 'FAB starts visible');

        await tester.drag(find.text('doc0.qdoc'), const Offset(0, -200));
        await tester.pumpAndSettle();
        expect(fabVisible(tester), isFalse, reason: 'scrolling down hides it');

        await tester.tap(find.text('doc15.qdoc'));
        await tester.pumpAndSettle();
        expect(find.text('doc editor doc15.qdoc'), findsOneWidget);

        router.go(AppRoutes.files);
        await tester.pumpAndSettle();

        expect(fabVisible(tester), isTrue, reason: 'back on the list (#1811)');
      }, createHttpClient: _qdocListingQuark().createHttpClient);
    });

    testWidgets('a doc opened from the home folder is at its own URL (#2078)', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        final router = await pumpRouted(
          tester,
          brightness: Brightness.light,
          initialLocation: AppRoutes.files,
          routes: routes(),
        );

        await tester.tap(find.text('doc1.qdoc'));
        await tester.pumpAndSettle();

        expect(location(router), AppRoutes.docFile('doc1.qdoc'));
        expect(find.text('doc editor doc1.qdoc'), findsOneWidget);
      }, createHttpClient: _qdocListingQuark().createHttpClient);
    });

    testWidgets('a /files deep link to a doc lands on the doc URL', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        final router = await pumpRouted(
          tester,
          brightness: Brightness.light,
          initialLocation: AppRoutes.filesPath('doc3.qdoc'),
          routes: routes(),
        );

        expect(location(router), AppRoutes.docFile('doc3.qdoc'));
        expect(find.text('doc editor doc3.qdoc'), findsOneWidget);
      }, createHttpClient: _qdocListingQuark().createHttpClient);
    });
  });

  // #2139: a member's grants are sparse, so the browser opens in their home
  // instead — but only when the URL names no path of its own.
  group('landing', () {
    late int statStatus;
    late String sharedWithMe;
    late String listing;
    late FakeIoQuark overrides;

    setUp(() async {
      await AppSettings.instance.setUsername('alice');
      AppSettings.instance.isAdmin.value = false;
      statStatus = 200;
      sharedWithMe = '{"items":[]}';
      listing = '[]';
      overrides = FakeIoQuark((method, url) async {
        if (url.path.endsWith('$apiBasePath/files/stat')) {
          return (
            status: statStatus,
            body: jsonEncode({
              'isDir': true,
              'fileType': 'folder',
              'name': 'docs',
            }),
          );
        }
        if (url.path.endsWith('$apiBasePath/access/mine')) {
          return (status: 200, body: sharedWithMe);
        }
        if (url.path.endsWith('$apiBasePath/files')) {
          return (status: 200, body: listing);
        }
        return (status: 200, body: '[]');
      });
    });

    tearDown(() async {
      AppSettings.instance.isAdmin.value = false;
      await AppSettings.instance.setUsername(null);
    });

    List<String> listedPaths(List<Uri> all) => all
        .where((u) => u.path.endsWith('$apiBasePath/files'))
        .map((u) => u.queryParameters['rootDir'] ?? '')
        .toList();

    Future<void> pumpBrowser(WidgetTester tester, {String? initialPath}) async {
      await pumpApp(
        tester,
        FileBrowserPage(initialPath: initialPath),
        brightness: Brightness.light,
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    group('the welcome (#2022)', () {
      const card = ValueKey('files_welcome');
      const upload = ValueKey('welcome_upload');
      const newFolder = ValueKey('welcome_new_folder');
      const vault = ValueKey('welcome_vault');

      testWidgets('a launch on a stored session is not greeted', (
        tester,
      ) async {
        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester);

          expect(find.byKey(card), findsNothing);
          expect(find.textContaining('Welcome'), findsNothing);
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets(
        'a new owner gets the start-here card until they dismiss it',
        (tester) async {
          AppSettings.instance.isAdmin.value = true;
          await AppSettings.instance.welcomeNewOwner();

          await HttpOverrides.runZoned(() async {
            await pumpBrowser(tester);

            expect(find.text('Welcome, alice'), findsOne);
            expect(find.byKey(upload), findsOne);
            expect(find.byKey(newFolder), findsOne);
            expect(find.byKey(vault), findsOne);

            await tester.tap(
              find.byKey(const ValueKey('welcome_card_dismiss')),
            );
            await tester.pump();

            expect(find.byKey(card), findsNothing);
          }, createHttpClient: overrides.createHttpClient);

          await AppSettings.instance.load();
          expect(AppSettings.instance.filesWelcome.value, FilesWelcome.none);
        },
      );

      testWidgets('finishing setup lands the owner on the card', (
        tester,
      ) async {
        setViewport(tester, const Size(1200, 2400));
        await AppSettings.instance.setUsername(null);
        await AppSettings.instance.acceptTerms();
        authStatusProbe = () async => const AuthStatus(setupComplete: false);
        authHttpClientFactory = () => AuthSaltClient(
          MockClient(
            (_) async =>
                http.Response(jsonEncode({'token': 'owner-token'}), 200),
          ),
        );
        addTearDown(() async {
          authStatusProbe = AuthService.checkStatus;
          authHttpClientFactory = () => sharedHttpClient;
          await AppSettings.instance.setSessionToken(null);
        });

        await HttpOverrides.runZoned(() async {
          await tester.pumpWidget(MaterialApp.router(routerConfig: router));
          await tester.pumpAndSettle();

          final fields = find.byType(TextFormField);
          await tester.enterText(fields.at(0), 'ada');
          await tester.enterText(fields.at(1), 'correct-horse-battery');
          await tester.enterText(fields.at(2), 'correct-horse-battery');
          await tester.tap(find.text('Create account'));
          await pumpWhileDeriving(tester);
          await tester.pumpAndSettle();

          expect(AppSettings.instance.filesWelcome.value, FilesWelcome.none);

          await tester.tap(find.byType(CheckboxListTile));
          await tester.pump();
          await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'Get started'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));

          expect(find.byType(FileBrowserPage), findsOne);
          expect(find.text('Welcome, ada'), findsOne);
          expect(find.byKey(upload), findsOne);

          EventsService.instance.stop();
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('the card fits a phone, labels and all', (tester) async {
        setViewport(tester, const Size(360, 640));
        AppSettings.instance.isAdmin.value = true;
        await AppSettings.instance.welcomeNewOwner();

        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester);

          expect(find.byKey(card), findsOne);
          expect(find.text('Upload'), findsOne);
          expect(find.text('New folder'), findsOne);
          expect(find.text('Open Vault'), findsOne);
          expect(tester.takeException(), isNull);
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('Vault is offered to a member too (#3461)', (tester) async {
        AppSettings.instance.isAdmin.value = false;
        await AppSettings.instance.welcomeNewOwner();

        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester);

          expect(find.byKey(upload), findsOne);
          expect(find.byKey(vault), findsOne);
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('a sign-in gets one line and no actions', (tester) async {
        AppSettings.instance.greetSignIn();

        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester);

          expect(find.text('Welcome back, alice'), findsOne);
          expect(find.byKey(upload), findsNothing);
          expect(find.byKey(newFolder), findsNothing);
          expect(find.byKey(vault), findsNothing);
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('a session with no stored name is greeted without one', (
        tester,
      ) async {
        await AppSettings.instance.setUsername(null);
        AppSettings.instance.isAdmin.value = true;
        AppSettings.instance.greetSignIn();

        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester);

          expect(find.text('Welcome back'), findsOne);
          expect(find.textContaining('null'), findsNothing);
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('a folder opened by its URL is not greeted', (tester) async {
        AppSettings.instance.greetSignIn();

        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester, initialPath: '/users/bob/shared');

          expect(find.byKey(card), findsNothing);
        }, createHttpClient: overrides.createHttpClient);
      });
    });

    testWidgets('users and groups say what they are for (#2476)', (
      tester,
    ) async {
      const note = ValueKey('folder_explainer');
      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester, initialPath: '/groups');
        expect(find.byKey(note), findsOne);
        expect(find.text('Group folders'), findsOne);

        await pumpBrowser(tester, initialPath: '/users');
        expect(find.text('Home folders'), findsOne);

        await pumpBrowser(tester);
        expect(find.byKey(note), findsNothing, reason: 'a home needs no note');
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('a folder whose stat fails is still listed at once', (
      tester,
    ) async {
      statStatus = 404;

      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester, initialPath: '/groups');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          listedPaths(overrides.requested),
          contains('groups'),
          reason: 'a failed stat must not leave the folder unlisted',
        );
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('an admin flag arriving late moves the admin off their home', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester);
        expect(listedPaths(overrides.requested), contains('users/alice'));

        AppSettings.instance.isAdmin.value = true;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          listedPaths(overrides.requested),
          contains(''),
          reason: 'the admin belongs at the root they would have landed on',
        );
      }, createHttpClient: overrides.createHttpClient);
    });

    // #3211: `isAdmin` is not saved between launches, so the first listing now
    // waits for `/auth/status`.
    group('the landing waits for /auth/status (#3211)', () {
      late Completer<http.Response> status;

      setUp(() async {
        EventsService.instance.stop();
        await AppSettings.instance.setSessionToken('session-token');
        authHttpClientFactory = () => MockClient((request) async {
          if (request.url.path.endsWith('$apiBasePath/auth/status')) {
            return status.future;
          }
          return http.Response('{}', 200);
        });
        resetSharedHttpClient();
      });

      tearDown(() async {
        authHttpClientFactory = () => sharedHttpClient;
        AuthService.stopWatchingAccount();
        await AppSettings.instance.setSessionToken(null);
      });

      http.Response answer({required bool isAdmin}) => http.Response(
        jsonEncode({'setup': true, 'username': 'alice', 'isAdmin': isAdmin}),
        200,
      );

      Future<void> mountThenSettle(
        WidgetTester tester,
        FutureOr<void> Function() settle,
      ) async {
        status = Completer<http.Response>();
        unawaited(AuthService.refreshAccount());
        await pumpBrowser(tester);
        expect(
          listedPaths(overrides.requested),
          isEmpty,
          reason: 'nothing is listed before the Quark says who is signed in',
        );
        expect(
          find.byType(QuarkLoader),
          findsWidgets,
          reason: 'the wait shows a loader, not a blank page',
        );
        await settle();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        EventsService.instance.stop();
      }

      testWidgets('an admin lists the root once', (tester) async {
        await HttpOverrides.runZoned(() async {
          await mountThenSettle(
            tester,
            () => status.complete(answer(isAdmin: true)),
          );

          expect(listedPaths(overrides.requested), ['']);
          expect(
            overrides.requested.where(
              (u) => u.path.endsWith('$apiBasePath/files/recent'),
            ),
            hasLength(1),
            reason: 'the recent strip is fetched once, for the root',
          );
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('an admin stays in their own folder when the URL names it', (
        tester,
      ) async {
        await HttpOverrides.runZoned(() async {
          status = Completer<http.Response>();
          unawaited(AuthService.refreshAccount());
          await pumpBrowser(tester, initialPath: 'users/alice');
          status.complete(answer(isAdmin: true));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump(const Duration(milliseconds: 100));
          EventsService.instance.stop();

          expect(AppSettings.instance.isAdmin.value, isTrue);
          final listed = listedPaths(overrides.requested);
          expect(listed, isNotEmpty);
          expect(listed.toSet(), {'users/alice'});
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('a member lists their home once', (tester) async {
        await HttpOverrides.runZoned(() async {
          await mountThenSettle(
            tester,
            () => status.complete(answer(isAdmin: false)),
          );

          expect(listedPaths(overrides.requested), ['users/alice']);
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('a failed status lists the home and says so', (tester) async {
        await HttpOverrides.runZoned(() async {
          await mountThenSettle(
            tester,
            () => status.complete(http.Response('', 500)),
          );

          expect(listedPaths(overrides.requested), ['users/alice']);
          expect(find.byType(SnackBar), findsOne);
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('a status that never answers stops holding the listing', (
        tester,
      ) async {
        await HttpOverrides.runZoned(() async {
          await mountThenSettle(
            tester,
            () => tester.pump(FileBrowserLandingConfig.accountWait),
          );

          expect(listedPaths(overrides.requested), ['users/alice']);
          expect(find.byType(SnackBar), findsOne);
          await tester.pump(kAuthRequestTimeout);
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('a deep link does not wait', (tester) async {
        await HttpOverrides.runZoned(() async {
          status = Completer<http.Response>();
          unawaited(AuthService.refreshAccount());
          await pumpBrowser(tester, initialPath: '/users/bob/shared');

          expect(listedPaths(overrides.requested), ['users/bob/shared']);
          status.complete(answer(isAdmin: true));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(listedPaths(overrides.requested), ['users/bob/shared']);
          EventsService.instance.stop();
        }, createHttpClient: overrides.createHttpClient);
      });
    });

    testWidgets("switching Quarks leaves the old one's folder behind", (
      tester,
    ) async {
      await AppSettings.instance.addHost(
        HostEntry(name: 'Cabin', hostAddress: 'http://cabin.local'),
      );
      final cabin = AppSettings.instance.activeIndex;
      await AppSettings.instance.setActiveIndex(cabin - 1);

      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester, initialPath: '/users/bob/shared');
        overrides.requested.clear();

        await AppSettings.instance.setActiveIndex(cabin);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final listings = overrides.requested.where(
          (u) => u.path.endsWith('$apiBasePath/files'),
        );
        expect(listings, isNotEmpty, reason: 'the new Quark is listed');
        expect(listings.map((u) => u.host).toSet(), {'cabin.local'});
        expect(
          listedPaths(overrides.requested),
          isNot(contains('users/bob/shared')),
          reason: 'that folder belonged to the last Quark',
        );
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('a member sees My files and Groups, an admin All files too', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester);

        expect(find.byKey(const ValueKey('file_shortcut_my_files')), findsOne);
        expect(find.byKey(const ValueKey('file_shortcut_groups')), findsOne);
        expect(
          find.byKey(const ValueKey('file_shortcut_all_files')),
          findsNothing,
          reason: 'only an admin can open the real root',
        );

        AppSettings.instance.isAdmin.value = true;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byKey(const ValueKey('file_shortcut_all_files')), findsOne);
      }, createHttpClient: overrides.createHttpClient);
    });

    for (final size in const [Size(360, 640), Size(1280, 800)]) {
      testWidgets('Trash is a shortcut at ${size.width.toInt()} wide', (
        tester,
      ) async {
        setViewport(tester, size);
        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester);

          final trash = find.byKey(const ValueKey('file_shortcut_trash'));
          expect(trash, findsOne);
          expect(
            find.descendant(of: trash, matching: find.text('Trash')),
            findsOne,
          );
          expect(tester.takeException(), isNull);
        }, createHttpClient: overrides.createHttpClient);
      });
    }

    testWidgets(
      'Shared with me stays out of the way until something is shared',
      (tester) async {
        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester);

          expect(
            find.byKey(const ValueKey('file_shortcut_shared_with_me')),
            findsNothing,
            reason: 'a shortcut that opens nothing is worse than no shortcut',
          );
        }, createHttpClient: overrides.createHttpClient);
      },
    );

    testWidgets('Shared with me appears once something has been shared', (
      tester,
    ) async {
      sharedWithMe = jsonEncode({
        'items': [
          {'relPath': 'users/bob/Trip', 'level': 'read', 'owner': 'bob'},
        ],
      });

      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester);

        expect(
          find.byKey(const ValueKey('file_shortcut_shared_with_me')),
          findsOne,
        );
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('Shared with me lists a lone share rather than opening it', (
      tester,
    ) async {
      sharedWithMe = jsonEncode({
        'items': [
          {'relPath': 'users/bob/Trip', 'level': 'read', 'owner': 'bob'},
        ],
      });

      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester);
        await tester.tap(
          find.byKey(const ValueKey('file_shortcut_shared_with_me')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(SharedRootsSheet), findsOne);
        expect(find.text('Shared by bob'), findsOne);
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets(
      'the list shows the chosen columns, and the picker changes them',
      (tester) async {
        listing = jsonEncode([
          {
            'name': 'budget.csv',
            'size': 2048,
            'isDir': false,
            'deviceName': 'Attic',
            'dirPath': 'users/alice/budget.csv',
            'modifiedAt': DateTime(
              2026,
              10,
              6,
              14,
              30,
            ).toUtc().toIso8601String(),
          },
        ]);
        Finder header(String column) =>
            find.byKey(ValueKey('file_sort_header_$column'));

        setViewport(tester, const Size(1000, 800));
        await HttpOverrides.runZoned(() async {
          await pumpBrowser(tester);

          expect(find.text('budget.csv'), findsOneWidget);
          expect(header('modified'), findsOneWidget);
          expect(header('size'), findsOneWidget);
          expect(header('type'), findsNothing);
          expect(header('device'), findsNothing);
          expect(find.text('Oct 6, 2026'), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('file_top_bar_views_column_kind')),
          );
          await tester.tap(
            find.byKey(const ValueKey('file_top_bar_views_column_size')),
          );
          await tester.pumpAndSettle();

          expect(header('type'), findsOneWidget);
          expect(find.text('Spreadsheet'), findsOneWidget);
          expect(header('size'), findsNothing);
          final prefs = await SharedPreferences.getInstance();
          expect(
            prefs.getStringList('fileListColumns'),
            unorderedEquals(['kind', 'modified']),
          );
        }, createHttpClient: overrides.createHttpClient);
      },
    );

    testWidgets('Shared with me asks which one when there are several', (
      tester,
    ) async {
      sharedWithMe = jsonEncode({
        'items': [
          {'relPath': 'users/bob/Trip', 'level': 'read', 'owner': 'bob'},
          {'relPath': 'Family', 'level': 'write', 'owner': 'carol'},
        ],
      });

      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester);
        await tester.tap(
          find.byKey(const ValueKey('file_shortcut_shared_with_me')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(SharedRootsSheet), findsOne);
        expect(find.text('Shared by bob'), findsOne);
        expect(find.text('Shared by carol'), findsOne);
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('a phone shows the path and sort row over a one-line list', (
      tester,
    ) async {
      setViewport(tester, const Size(390, 844));
      listing = jsonEncode([
        {
          'name': 'budget.csv',
          'size': 48230,
          'isDir': false,
          'deviceName': 'Attic',
          'dirPath': 'users/alice/budget.csv',
          'modifiedAt': DateTime(2024, 10, 6, 14, 30).toUtc().toIso8601String(),
        },
      ]);

      await HttpOverrides.runZoned(() async {
        await pumpBrowser(tester);

        final chip = find.byKey(const ValueKey('file_sort_view_chip'));
        expect(chip, findsOne);
        expect(
          find.byKey(const ValueKey('file_sort_header_name')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('app_bar_bottom_menu')), findsNothing);
        expect(find.byKey(const ValueKey('file_top_bar_search')), findsOne);
        expect(
          tester
              .getCenter(find.byKey(const ValueKey('file_shortcut_groups')))
              .dy,
          greaterThan(tester.getCenter(chip).dy),
          reason: 'the shortcuts are chips under the path and sort row',
        );
        expect(find.text('Oct 6, 2024 · 47.1 KB'), findsOne);

        await tester.tap(chip);
        await tester.pumpAndSettle();
        expect(find.byType(FileSortViewSheet), findsOne);
        expect(tester.takeException(), isNull);
      }, createHttpClient: overrides.createHttpClient);
    });
  });

  // #1781: the Files page shows what the last launch left on disk until the
  // Quark answers, and keeps showing it when the Quark cannot be reached.
  group('snapshot', () {
    final landing = homePath('alice');
    late _SlowDisk disk;
    late FileBrowserCache appCache;

    setUp(() async {
      await AppSettings.instance.setUsername('alice');
      AppSettings.instance.isAdmin.value = false;
      StorageService.invalidateDeviceCache();
      disk = _SlowDisk({
        landing: [_snapshotFile('last-launch.txt').toJson()],
      });
      appCache = FileBrowserCache.instance;
      FileBrowserCache.instance = FileBrowserCache(
        store: disk,
        account: () => (host: 'http://localhost:8080', username: 'alice'),
        accountChanges: ChangeNotifier(),
      );
    });

    tearDown(() async {
      FileBrowserCache.instance = appCache;
      StorageService.invalidateDeviceCache();
      await AppSettings.instance.setUsername(null);
    });

    Future<void> coldLaunch(WidgetTester tester) async {
      unawaited(FileBrowserCache.instance.hydrate());
      await pumpApp(
        tester,
        const FileBrowserPage(),
        brightness: Brightness.light,
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets(
      'a cold launch shows the last listing before the Quark answers',
      (tester) async {
        final quark = FakeIoQuark(
          (method, url) => Completer<FakeIoReply>().future,
        );

        await HttpOverrides.runZoned(() async {
          await coldLaunch(tester);
          expect(
            find.text('last-launch.txt'),
            findsNothing,
            reason: 'the disk has not been read yet',
          );

          disk.readDone.complete();
          await tester.pump();
          await tester.pump();

          expect(find.text('last-launch.txt'), findsOneWidget);
          expect(find.byType(FolderRouteErrorState), findsNothing);
        }, createHttpClient: quark.createHttpClient);
      },
    );

    testWidgets('an unreachable Quark leaves the last listing on screen', (
      tester,
    ) async {
      final quark = FakeIoQuark(
        (method, url) =>
            Future.error(const SocketException('No route to host')),
      );
      disk.readDone.complete();

      await HttpOverrides.runZoned(() async {
        await coldLaunch(tester);
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('last-launch.txt'), findsOneWidget);
        expect(find.byType(FolderRouteErrorState), findsNothing);
      }, createHttpClient: quark.createHttpClient);
    });

    testWidgets("the Quark's answer replaces the snapshot", (tester) async {
      final quark = _snapshotAnswering(
        listing: jsonEncode([_snapshotFile('fresh.txt').toJson()]),
      );
      disk.readDone.complete();

      await HttpOverrides.runZoned(() async {
        await coldLaunch(tester);
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('fresh.txt'), findsOneWidget);
        expect(find.text('last-launch.txt'), findsNothing);
        expect(jsonEncode(disk.written['files']), contains('fresh.txt'));
      }, createHttpClient: quark.createHttpClient);
    });
  });

  // The storage footer used to fetch health once, when it was first built, so
  // nothing the page did afterward ever changed it (#2151).
  group('storage footer', () {
    testWidgets('the refresh button updates the storage footer', (
      tester,
    ) async {
      final second = Completer<String>();
      final quark = _healthQuark([
        Future.value(_healthReading(10)),
        second.future,
      ]);

      await HttpOverrides.runZoned(() async {
        await pumpApp(
          tester,
          const FileBrowserPage(),
          size: wideViewport,
          brightness: Brightness.light,
          settle: true,
        );
        expect(find.textContaining('10.0 GB / 100.0 GB'), findsOneWidget);

        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1100)),
        );
        await tester.tap(find.byKey(const ValueKey('refresh_button')));
        await tester.pump();
        expect(
          find.textContaining('10.0 GB / 100.0 GB'),
          findsOneWidget,
          reason: 'the last reading stays up while the refresh is in flight',
        );

        second.complete(_healthReading(25));
        await tester.pumpAndSettle();
        expect(find.textContaining('25.0 GB / 100.0 GB'), findsOneWidget);
      }, createHttpClient: quark.createHttpClient);
    });

    // Health is far slower than the listing on a real Quark (#2189).
    testWidgets('a slow health reading does not hold up the file listing', (
      tester,
    ) async {
      final health = Completer<String>();
      final quark = _healthQuark([health.future]);

      await HttpOverrides.runZoned(() async {
        await pumpApp(
          tester,
          const FileBrowserPage(),
          size: wideViewport,
          brightness: Brightness.light,
        );
        await tester.pump();
        expect(
          quark.requested.map((url) => url.path),
          contains('$apiBasePath/files'),
        );
        expect(find.textContaining('10.0 GB / 100.0 GB'), findsNothing);

        health.complete(_healthReading(10));
        await tester.pumpAndSettle();
        expect(find.textContaining('10.0 GB / 100.0 GB'), findsOneWidget);
      }, createHttpClient: quark.createHttpClient);
    });
  });
}
