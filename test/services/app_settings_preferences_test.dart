import 'dart:convert';

import 'package:flutter/painting.dart' show FontWeight;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';
import '../support/auth_salt.dart';
import '../support/fake_quark_http.dart';
import '../support/secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;

  useFakeQuark();
  setUp(mockSecureStorage);

  // #2022: Files greets a new owner with a card that stays until dismissed,
  // and greets an explicit sign-in once. The first is a persisted per-host
  // flag; the second lives in memory, so a reload on a stored session greets
  // nobody.
  group('files welcome', () {
    setUp(() async {
      // An account with no vault (#3461).
      final prevVaultKeyFetch = vaultKeyFetch;
      vaultKeyFetch = ({sessionToken}) async => null;
      addTearDown(() => vaultKeyFetch = prevVaultKeyFetch);
      await useTestAppSettings(
        hosts: [
          HostEntry(name: 'One', hostAddress: 'http://one.local'),
          HostEntry(name: 'Two', hostAddress: 'http://two.local'),
        ],
        mockStorage: false,
      );
    });

    tearDown(() => authHttpClientFactory = () => sharedHttpClient);

    test('nobody is greeted on a plain launch', () {
      expect(settings.filesWelcome.value, FilesWelcome.none);
    });

    group('a new owner', () {
      test('is owed the card until it is dismissed, across reloads', () async {
        await settings.welcomeNewOwner();
        expect(settings.filesWelcome.value, FilesWelcome.newOwner);

        await settings.load();
        expect(settings.filesWelcome.value, FilesWelcome.newOwner);

        await settings.dismissFilesWelcome();
        expect(settings.filesWelcome.value, FilesWelcome.none);

        await settings.load();
        expect(settings.filesWelcome.value, FilesWelcome.none);
      });

      test('is welcomed on that Quark only', () async {
        await settings.welcomeNewOwner();

        await settings.setActiveIndex(1);
        expect(settings.filesWelcome.value, FilesWelcome.none);

        await settings.setActiveIndex(0);
        expect(settings.filesWelcome.value, FilesWelcome.newOwner);
      });

      test('is forgotten with the Quark', () async {
        await settings.welcomeNewOwner();
        await settings.removeHost(0);
        await settings.addHost(
          HostEntry(name: 'One', hostAddress: 'http://one.local'),
        );

        expect(settings.filesWelcome.value, FilesWelcome.none);
        await settings.load();
        expect(settings.filesWelcome.value, FilesWelcome.none);
      });

      test('keeps the card through a later sign-in', () async {
        await settings.welcomeNewOwner();
        settings.greetSignIn();

        expect(settings.filesWelcome.value, FilesWelcome.newOwner);
      });
    });

    group('an explicit sign-in', () {
      test('is greeted until a reload', () async {
        settings.greetSignIn();
        expect(settings.filesWelcome.value, FilesWelcome.signedIn);

        await settings.load();
        expect(settings.filesWelcome.value, FilesWelcome.none);
      });

      test('is greeted on that Quark only, and can be dismissed', () async {
        settings.greetSignIn();

        await settings.setActiveIndex(1);
        expect(settings.filesWelcome.value, FilesWelcome.none);

        await settings.setActiveIndex(0);
        expect(settings.filesWelcome.value, FilesWelcome.signedIn);

        await settings.dismissFilesWelcome();
        expect(settings.filesWelcome.value, FilesWelcome.none);
      });

      test(
        'AuthService.login asks for the greeting, name already stored',
        () async {
          authHttpClientFactory = () => AuthSaltClient(
            MockClient(
              (_) async =>
                  http.Response(jsonEncode({'token': 'plain-token'}), 200),
            ),
          );
          String? nameWhenGreeted;
          void record() {
            if (settings.filesWelcome.value == FilesWelcome.signedIn) {
              nameWhenGreeted = settings.username;
            }
          }

          settings.filesWelcome.addListener(record);
          addTearDown(() => settings.filesWelcome.removeListener(record));

          await AuthService.login(username: 'bob', password: 'hunter2hunter2');

          expect(settings.filesWelcome.value, FilesWelcome.signedIn);
          expect(nameWhenGreeted, 'bob');
        },
      );

      test(
        'a first sign-in is not greeted until its phrase is accepted',
        () async {
          // An account with no recovery key is given a phrase to show, once
          // its chat keys are wrapped under it.
          chatKeysOnSignIn =
              ({
                required password,
                phraseWrapKey,
                required sessionToken,
                authSalt,
              }) async => null;
          addTearDown(
            () => chatKeysOnSignIn =
                ({
                  required password,
                  phraseWrapKey,
                  required sessionToken,
                  authSalt,
                }) => ChatKeysController.instance.signedIn(
                  password: password,
                  phraseWrapKey: phraseWrapKey,
                  sessionToken: sessionToken,
                  authSalt: authSalt,
                ),
          );
          authHttpClientFactory = () => AuthSaltClient(
            MockClient(
              (request) async =>
                  request.url.path == '$apiBasePath/auth/recovery-key'
                  ? http.Response('', 204)
                  : http.Response(
                      jsonEncode({'token': 't', 'legacyRecovery': true}),
                      200,
                    ),
            ),
          );

          final result = await AuthService.login(
            username: 'bob',
            password: 'hunter2hunter2',
          );
          expect(settings.filesWelcome.value, FilesWelcome.none);

          await AuthService.acceptSession(result);
          expect(settings.filesWelcome.value, FilesWelcome.signedIn);
        },
      );
    });
  });

  // #4766: the music equalizer belongs to the account on this device and
  // never crosses to another account or to the Quark.
  group('music equalizer', () {
    final bassy = EqualizerSettings(
      enabled: true,
      preampDb: -2,
      gainsDb: EqualizerPreset.moreBass.gainsDb,
    );

    Future<void> load({bool signedIn = true}) => useTestAppSettings(
      hosts: [HostEntry(name: 'One', hostAddress: 'http://one.local')],
      sessionToken: signedIn ? 'token' : null,
      username: 'alice',
      mockStorage: false,
    );

    test('is off for an account that never set it', () async {
      await load();
      expect(settings.musicEqualizer.value, EqualizerSettings.off);
    });

    test('follows the account, and another account starts off', () async {
      await load();
      await settings.setMusicEqualizer(bassy);

      await settings.setUsername('bob');
      expect(settings.musicEqualizer.value, EqualizerSettings.off);

      await settings.setUsername('alice');
      expect(settings.musicEqualizer.value, bassy);
    });

    test('survives a restart', () async {
      await load();
      await settings.setMusicEqualizer(bassy);
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString('personalSettings')!;

      await useTestAppSettings(
        hosts: [HostEntry(name: 'One', hostAddress: 'http://one.local')],
        preferences: {
          'usernames': jsonEncode({'http://one.local': 'alice'}),
          'personalSettings': stored,
        },
        mockStorage: false,
      );
      expect(settings.musicEqualizer.value, bassy);
    });

    test('is never uploaded with the personal settings', () async {
      await load();
      await settings.setMusicEqualizer(bassy);
      final puts = <Map<String, dynamic>>[];
      answerWith((request) {
        if (request.method == 'PUT') {
          puts.add(jsonDecode(request.body) as Map<String, dynamic>);
        }
        return http.Response('{}', 200);
      });

      await SettingsService.refreshPersonalSettings();

      expect(puts, isNotEmpty);
      for (final body in puts) {
        expect(body.keys, isNot(contains('musicEqualizer')));
      }
    });
  });

  // The choices made on this device, each kept in shared preferences: each has
  // to survive a restart, start at its default, and fall back to the default
  // when what is stored is not something it knows.
  group('device preferences', () {
    Future<void> loadWith(Map<String, Object> prefs) =>
        useTestAppSettings(preferences: prefs, mockStorage: false);

    for (final (name, read, byDefault, persisted, unknown, change, stored)
        in <
          (
            String,
            Object Function(),
            Object,
            (Map<String, Object>, Object),
            Map<String, Object>?,
            (Future<void> Function(), Object),
            Map<String, Object>,
          )
        >[
          // #2510: A-Z, the order the sidebar showed before it had a sort.
          (
            'album sort',
            () => settings.albumSort.value,
            AlbumSort.nameAsc,
            ({'albumSort': 'oldest'}, AlbumSort.oldest),
            {'albumSort': 'garbage'},
            (() => settings.setAlbumSort(AlbumSort.newest), AlbumSort.newest),
            {'albumSort': 'newest'},
          ),
          // #2509, #2592: newest taken first.
          (
            'photo sort',
            () =>
                (settings.photoSortField.value, settings.photoSortOrder.value),
            (PhotoSortField.taken, PhotoSortOrder.desc),
            (
              {'photoSortField': 'name', 'photoSortOrder': 'asc'},
              (PhotoSortField.name, PhotoSortOrder.asc),
            ),
            {'photoSortField': 'garbage', 'photoSortOrder': 'garbage'},
            (
              () => settings.setPhotoSort(
                PhotoSortField.name,
                PhotoSortOrder.asc,
              ),
              (PhotoSortField.name, PhotoSortOrder.asc),
            ),
            {'photoSortField': 'name', 'photoSortOrder': 'asc'},
          ),
          // #1565, #1566: Modified and Size.
          (
            'Files list columns',
            () => settings.fileListColumns.value,
            {FileListColumn.modified, FileListColumn.size},
            (
              {
                'fileListColumns': <String>['kind', 'device'],
              },
              {FileListColumn.kind, FileListColumn.device},
            ),
            {
              'fileListColumns': <String>['kind', 'garbage'],
            },
            (
              () async {
                await settings.setFileListColumnVisible(
                  FileListColumn.kind,
                  true,
                );
                await settings.setFileListColumnVisible(
                  FileListColumn.size,
                  false,
                );
              },
              {FileListColumn.kind, FileListColumn.modified},
            ),
            {
              'fileListColumns': unorderedEquals(['kind', 'modified']),
            },
          ),
          // #1746: off, so nobody sees sample content they never asked for.
          (
            'demo mode',
            () => settings.demoMode.value,
            false,
            ({'demoMode': true}, true),
            null,
            (() => settings.setDemoMode(true), true),
            {'demoMode': true},
          ),
          // #4662: "More apps" drawer disclosure stays local to this device.
          (
            'drawer more apps expanded',
            () => settings.drawerMoreAppsExpanded.value,
            false,
            ({'drawerMoreAppsExpanded': true}, true),
            null,
            (() => settings.setDrawerMoreAppsExpanded(true), true),
            {'drawerMoreAppsExpanded': true},
          ),
        ]) {
      group(name, () {
        test('is the default until changed', () async {
          await loadWith({});

          expect(read(), byDefault);
        });

        test('reads a persisted choice on load', () async {
          await loadWith(persisted.$1);

          expect(read(), persisted.$2);
        });

        if (unknown != null) {
          test(
            'an unrecognized persisted value falls back to the default',
            () async {
              await loadWith(unknown);

              expect(read(), byDefault);
            },
          );
        }

        test('changing it publishes and persists the choice', () async {
          await loadWith({});

          await change.$1();

          expect(read(), change.$2);
          final prefs = await SharedPreferences.getInstance();
          for (final MapEntry(:key, :value) in stored.entries) {
            expect(prefs.get(key), value, reason: key);
          }
          await settings.load();
          expect(read(), change.$2, reason: 'after a restart');
        });
      });
    }

    test(
      'photo sort keeps an explicit date-added choice made before #2592',
      () async {
        await loadWith({'photoSortField': 'added', 'photoSortOrder': 'desc'});

        expect(settings.photoSortField.value, PhotoSortField.added);
      },
    );

    test(
      'Files list columns keeps a choice of no optional columns at all',
      () async {
        await loadWith({'fileListColumns': <String>[]});

        expect(settings.fileListColumns.value, isEmpty);
      },
    );

    test('switching demo mode off again clears the persisted flag', () async {
      await loadWith({'demoMode': true});

      await settings.setDemoMode(false);

      expect(settings.demoMode.value, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('demoMode'), isFalse);
    });

    test(
      'collapsing drawer more apps clears the persisted flag across restart',
      () async {
        await loadWith({'drawerMoreAppsExpanded': true});
        expect(settings.drawerMoreAppsExpanded.value, isTrue);

        await settings.setDrawerMoreAppsExpanded(false);

        expect(settings.drawerMoreAppsExpanded.value, isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('drawerMoreAppsExpanded'), isFalse);
        await settings.load();
        expect(settings.drawerMoreAppsExpanded.value, isFalse);
      },
    );
  });

  // #4853, #4856: the book reader's "Text and page" settings are kept on this
  // device for each person, survive a restart, and are forgotten by a reset.
  group('reader settings', () {
    const large = ReaderSettings(
      textSize: 34,
      weight: FontWeight.w600,
      lineHeight: 1.8,
      sideMargin: 36,
      paragraphStyle: BookParagraphStyle.indent,
      textAlign: BookTextAlign.justify,
      letterSpacing: 1.2,
      wordSpacing: 3.5,
    );

    Future<void> load({String? user}) => useTestAppSettings(
      hosts: [HostEntry(name: 'One', hostAddress: 'http://one.local')],
      preferences: {
        if (user != null) 'usernames': jsonEncode({'http://one.local': user}),
      },
      mockStorage: false,
    );

    test('none until something is picked', () async {
      await load(user: 'alice');
      expect(settings.readerSettings, isNull);
    });

    test("each person on the device keeps their own", () async {
      await load(user: 'alice');
      await settings.setReaderSettings(large);
      expect(settings.readerSettings, large);

      await settings.setUsername('bob');
      expect(settings.readerSettings, isNull, reason: "bob has not picked any");

      await settings.setUsername('alice');
      expect(settings.readerSettings, large);
    });

    test('survive a restart', () async {
      await load(user: 'alice');
      await settings.setReaderSettings(large);
      final prefs = await SharedPreferences.getInstance();
      final stored = {for (final key in prefs.getKeys()) key: prefs.get(key)!};

      await useTestAppSettings(preferences: stored, mockStorage: false);
      expect(settings.readerSettings, large);
    });

    test('a reset forgets them', () async {
      await load(user: 'alice');
      await settings.setReaderSettings(large);
      await settings.setReaderSettings(null);
      expect(settings.readerSettings, isNull);
    });

    test("without an account they are the device's", () async {
      await load();
      await settings.setReaderSettings(large);
      expect(settings.readerSettings, large);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('readerSettings'), isNotNull);
    });

    group('reading tips seen (#4916)', () {
      test(
        'false until dismissed, kept per account, survives restart',
        () async {
          await load(user: 'alice');
          expect(settings.readerTipsSeen, isFalse);
          expect(settings.pdfReaderTipsSeen, isFalse);

          await settings.setReaderTipsSeen(true);
          expect(settings.readerTipsSeen, isTrue);
          expect(settings.pdfReaderTipsSeen, isFalse);

          await settings.setUsername('bob');
          expect(settings.readerTipsSeen, isFalse);

          await settings.setPdfReaderTipsSeen(true);
          expect(settings.pdfReaderTipsSeen, isTrue);

          await settings.setUsername('alice');
          expect(settings.readerTipsSeen, isTrue);
          expect(settings.pdfReaderTipsSeen, isFalse);

          // Resetting reader text/page settings does not forget tips seen.
          await settings.setReaderSettings(large);
          await settings.setReaderSettings(null);
          expect(settings.readerTipsSeen, isTrue);

          final prefs = await SharedPreferences.getInstance();
          final stored = {
            for (final key in prefs.getKeys()) key: prefs.get(key)!,
          };
          await useTestAppSettings(preferences: stored, mockStorage: false);
          expect(settings.readerTipsSeen, isTrue);
          expect(settings.pdfReaderTipsSeen, isFalse);
        },
      );

      test('without an account tips seen is kept device-wide', () async {
        await load();
        expect(settings.readerTipsSeen, isFalse);
        await settings.setReaderTipsSeen(true);
        await settings.setPdfReaderTipsSeen(true);
        expect(settings.readerTipsSeen, isTrue);
        expect(settings.pdfReaderTipsSeen, isTrue);

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('readerTipsSeen'), isTrue);
        expect(prefs.getBool('pdfReaderTipsSeen'), isTrue);
      });
    });
  });

  // #2740: the theme color is the user's own when they picked one, otherwise the
  // Quark's, and what it resolved to is remembered per host so the sign-in
  // page wears it.
  group('theme color', () {
    const twoHosts = [
      {'name': 'One', 'hostAddress': 'http://one.local'},
      {'name': 'Two', 'hostAddress': 'http://two.local'},
    ];

    /// Boots [AppSettings] on [twoHosts] with [themeColors] cached, host one active.
    Future<void> loadWith([Map<String, String>? themeColors]) =>
        useTestAppSettings(
          preferences: {
            'hosts': jsonEncode(twoHosts),
            'activeHostIndex': 0,
            'themeColors': ?(themeColors == null
                ? null
                : jsonEncode(themeColors)),
          },
          mockStorage: false,
        );

    Future<Map<String, dynamic>> cached() async {
      final prefs = await SharedPreferences.getInstance();
      return jsonDecode(prefs.getString('themeColors') ?? '{}')
          as Map<String, dynamic>;
    }

    group('resolution', () {
      test('nothing known is classic', () async {
        await loadWith();

        expect(settings.themeColor.value, QuarkThemeColor.classic);
        expect(settings.quarkThemeColor.value, isNull);
        expect(settings.userThemeColor.value, isNull);
      });

      test("a signed-out user gets the Quark's default", () async {
        await loadWith();

        await settings.setQuarkThemeColor('lime');

        expect(settings.themeColor.value, QuarkThemeColor.lime);
      });

      test("the user's own theme color wins over the Quark's", () async {
        await loadWith();

        await settings.setQuarkThemeColor('lime');
        await settings.setUserThemeColor('#aabbcc');

        expect(settings.themeColor.value.storageValue, '#aabbcc');
      });

      test("an empty override follows the Quark's, live", () async {
        await loadWith();
        await settings.setQuarkThemeColor('lime');
        await settings.setUserThemeColor('violet');

        await settings.setUserThemeColor('');
        expect(settings.themeColor.value, QuarkThemeColor.lime);

        await settings.setQuarkThemeColor('pink');
        expect(settings.themeColor.value, QuarkThemeColor.pink);

        await settings.setQuarkThemeColor('');
        expect(settings.themeColor.value, QuarkThemeColor.classic);
      });

      test('an unknown name falls back to classic', () async {
        await loadWith();

        await settings.setQuarkThemeColor('chartreuse');

        expect(settings.themeColor.value, QuarkThemeColor.classic);
      });
    });

    group('the per-host cache', () {
      test('is loaded at startup, before anything is fetched', () async {
        await loadWith({'http://one.local': 'violet'});

        expect(settings.themeColor.value, QuarkThemeColor.violet);
      });

      test('records what the theme color resolved to', () async {
        await loadWith();

        await settings.setQuarkThemeColor('lime');
        expect(await cached(), {'http://one.local': 'lime'});

        await settings.setUserThemeColor('violet');
        expect(await cached(), {'http://one.local': 'violet'});

        // Back on the default theme color there is nothing worth remembering.
        await settings.setUserThemeColor('');
        await settings.setQuarkThemeColor('');
        expect(await cached(), isEmpty);
      });

      // #2773: undoing a pick has to undo what it cached too, or the cache
      // keeps a color the Quark never accepted.
      test('is put back with the rest when a pick is undone', () async {
        await loadWith({'http://one.local': 'lime'});
        final restore = settings.snapshotThemeColor();

        await settings.setUserThemeColor('violet');
        expect(await cached(), {'http://one.local': 'violet'});

        await restore();
        expect(settings.userThemeColor.value, isNull);
        expect(settings.themeColor.value, QuarkThemeColor.lime);
        expect(await cached(), {'http://one.local': 'lime'});
      });

      test("stands until the user's own theme color is known", () async {
        await loadWith({'http://one.local': 'violet'});

        // The Quark's default arrives first, at the sign-in page: no change,
        // or the color would move again after signing in.
        await settings.setQuarkThemeColor('lime');
        expect(settings.themeColor.value, QuarkThemeColor.violet);

        await settings.setUserThemeColor('');
        expect(settings.themeColor.value, QuarkThemeColor.lime);
      });

      test('survives signing out', () async {
        await loadWith();
        await settings.setQuarkThemeColor('lime');
        await settings.setUserThemeColor('violet');

        await settings.setUserThemeColor(null);

        expect(settings.themeColor.value, QuarkThemeColor.violet);
        expect(await cached(), {'http://one.local': 'violet'});
      });

      test('switching hosts switches color at once', () async {
        await loadWith({
          'http://one.local': 'violet',
          'http://two.local': 'pink',
        });
        await settings.setQuarkThemeColor('lime');
        await settings.setUserThemeColor('violet');

        await settings.setActiveIndex(1);

        expect(settings.themeColor.value, QuarkThemeColor.pink);
        // Host one's theme colors do not follow the user to host two.
        expect(settings.quarkThemeColor.value, isNull);
        expect(settings.userThemeColor.value, isNull);

        await settings.setActiveIndex(0);
        expect(settings.themeColor.value, QuarkThemeColor.violet);
      });

      test('a host never seen shows the default until it answers', () async {
        await loadWith({'http://one.local': 'violet'});

        await settings.setActiveIndex(1);
        expect(settings.themeColor.value, QuarkThemeColor.classic);

        await settings.setQuarkThemeColor('lime');
        expect(settings.themeColor.value, QuarkThemeColor.lime);
        expect(await cached(), {
          'http://one.local': 'violet',
          'http://two.local': 'lime',
        });
      });

      test('removing a host forgets its theme color', () async {
        await loadWith({
          'http://one.local': 'violet',
          'http://two.local': 'pink',
        });

        await settings.removeHost(0);

        expect(await cached(), {'http://two.local': 'pink'});
        expect(settings.activeHost, 'http://two.local');
        expect(settings.themeColor.value, QuarkThemeColor.pink);
      });
    });
  });
}
