import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show Orientation;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/services/demo_http_client.dart';
import 'package:quark/services/demo_library.dart';
import 'package:quark/services/demo_quark.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/local_trust_overrides_io.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark/utils/photo_disk_cache_config.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        AlbumSort,
        EqualizerPreset,
        EqualizerSettings,
        PhotoMapTileSource,
        QuarkThemeColor,
        ReplayGainMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_settings.dart';

const _home = 'https://home.local';

/// #5668: demo mode answers every service from the app's own samples, opens
/// no connection, and leaves the saved Quarks and sessions alone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettings.instance;

  Future<void> signedInAtHome({bool demo = false}) => useTestAppSettings(
    hosts: [HostEntry(name: 'Home', hostAddress: _home)],
    sessionToken: 'real-token',
    username: 'maria',
  ).then((_) => settings.setDemoMode(demo));

  tearDown(() => settings.setDemoMode(false));

  group('isolation', () {
    test('the demo Quark stands in for the saved one until it ends', () async {
      await signedInAtHome(demo: true);

      expect(settings.activeHost, demoHostAddress);
      expect(settings.activeHostNotifier.value, demoHostAddress);
      expect(settings.bearerToken, demoSessionToken);
      expect(settings.username, demoUsername);
      expect(settings.hasAcceptedTerms.value, isTrue);
      expect(settings.hosts.single.hostAddress, _home);

      await settings.setDemoMode(false);

      expect(settings.activeHost, _home);
      expect(settings.sessionTokenNotifier.value, 'real-token');
      expect(settings.username, 'maria');
    });

    test('a relaunch reopens the demo and still keeps the session', () async {
      await signedInAtHome(demo: true);

      await settings.load();

      expect(settings.demoMode.value, isTrue);
      expect(settings.activeHost, demoHostAddress);
      expect(settings.sessionTokenFor(_home), 'real-token');
    });

    test('signing out only ends the demo', () async {
      await signedInAtHome(demo: true);

      await AuthService.logout();

      expect(settings.demoMode.value, isFalse);
      expect(settings.sessionToken, 'real-token');
    });

    test('a cleared session only ends the demo', () async {
      await signedInAtHome(demo: true);

      await settings.setSessionToken(null);

      expect(settings.demoMode.value, isFalse);
      expect(settings.sessionToken, 'real-token');
    });

    test('the demo account never overwrites the saved username', () async {
      await signedInAtHome(demo: true);

      await AuthService.refreshAccount();

      expect(settings.usernameFor(_home), 'maria');
      expect(settings.apps.value, demoApps.toSet());
      expect(settings.isAdmin.value, isFalse);
    });

    test('adding or picking a real Quark ends the demo', () async {
      await signedInAtHome(demo: true);
      await settings.setActiveIndex(0);
      expect(settings.activeHost, _home);

      await settings.setDemoMode(true);
      await settings.addHost(
        HostEntry(name: 'Cabin', hostAddress: 'https://cabin.local'),
      );
      expect(settings.demoMode.value, isFalse);
      expect(settings.activeHost, 'https://cabin.local');
    });

    test('a pre-#1645 token goes to the saved Quark, not the demo', () async {
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Home', hostAddress: _home)],
        preferences: {'demoMode': true},
        secureStorage: {'session_token': 'old-token'},
      );

      expect(settings.demoMode.value, isTrue);
      expect(settings.sessionTokenFor(_home), 'old-token');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('hosts'), isNot(contains('demo')));
    });

    test('SharedPreferences stays byte-for-byte unchanged and prior in-memory '
        'settings are restored (#6034)', () async {
      String snapshotPrefs(
        SharedPreferences prefs, {
        bool ignoreDemoFlag = false,
      }) {
        final keys =
            prefs
                .getKeys()
                .where((key) => !ignoreDemoFlag || key != 'demoMode')
                .toList()
              ..sort();
        return jsonEncode({
          for (final key in keys)
            key: switch (prefs.get(key)) {
              final List<Object?> list => List<Object?>.of(list),
              final other => other,
            },
        });
      }

      final bassy = EqualizerSettings(
        enabled: true,
        preampDb: -2,
        gainsDb: EqualizerPreset.moreBass.gainsDb,
      );
      const realReader = ReaderSettings(textSize: 34);
      const realPdfView = PdfViewSettings(trimMargins: true);
      final realTrim = PdfMarginTrim(
        odd: const PdfPageBounds(
          left: 0.05,
          top: 0.05,
          right: 0.95,
          bottom: 0.95,
        ),
      );

      await signedInAtHome();
      await settings.setThemeMode(ThemeMode.dark);
      await settings.setRefreshIntervalSeconds(45);
      await settings.setDocumentAutoSave(false);
      await settings.setDocumentDarkPage(true);
      await settings.setPhotoDownloadFormat(PhotoDownloadFormat.compatible);
      await settings.setDownloadFormat('report.qdoc', CopyFormat.pdf);
      await settings.setRemoveDownloadLocation(false);
      await settings.setRemoveDownloadCamera(true);
      await settings.setHighContrast(true);
      await settings.applyPhotoMap(
        enabled: true,
        tiles: PhotoMapTileSource.custom,
        customTileUrl: 'https://tiles.home.local/{z}/{x}/{y}.png',
      );
      await settings.setLeftHanded(true);
      await settings.setMusicEqualizer(bassy);
      await settings.setReplayGainMode(ReplayGainMode.album);
      await settings.setLongAudioSpeed(1.5);
      await settings.setChatVoiceSpeed(1.5);
      await settings.setReadAloudSpeed(1.25);
      await settings.setReadAloudVoiceForLanguage('en', 'voice-real');
      await settings.setReaderSettings(realReader);
      await settings.setPdfViewSettings(Orientation.portrait, realPdfView);
      await settings.setReaderTipsSeen(true);
      await settings.setPdfReaderTipsSeen(false);
      await settings.setPdfMarginTrim('book-real', realTrim);
      await settings.setPhotoPreviewCacheBytes(
        PhotoDiskCacheConfig.previewBudgetChoices.last,
      );
      await settings.setDefaultCalendarView(CalendarView.month);
      await settings.setDrawerMoreAppsExpanded(true);
      await settings.setDrawerOrder(['photos', 'files']);
      await settings.setLandingApp('photos');
      await settings.setPinnedApps(['photos', 'music']);
      await settings.setPhotoSort(PhotoSortField.name, PhotoSortOrder.asc);
      await settings.setStackPhotos(false);
      await settings.setAlbumCustomOrder(7, true);
      await settings.unstackPhotos('stack-real');
      await settings.setPhotoStackPick('stack-real', 'photo-real');
      await settings.setFileListColumnVisible(FileListColumn.kind, true);
      await settings.setFileBrowserViewMode(FileBrowserViewMode.grid);
      await settings.setLastUploadSerial('serial-real');
      await settings.setAlbumSort(AlbumSort.newest);
      await settings.recordKeyedAccount('maria', auth: true, recovery: false);
      await settings.setQuarkThemeColor('lime');
      await settings.setUserThemeColor('violet');
      await settings.acceptTerms();
      await settings.welcomeNewOwner();
      settings.isAdmin.value = true;
      settings.userId.value = 42;
      settings.avatarUpdatedAt.value = 1700000000;
      settings.shortRecoveryPhrase.value = true;
      settings.setApps(
        {'files', 'photos', 'music'},
        grantable: {'files', 'photos', 'music', 'calendar'},
      );

      final prefs = await SharedPreferences.getInstance();
      final beforeAll = snapshotPrefs(prefs);
      final beforeSettings = snapshotPrefs(prefs, ignoreDemoFlag: true);

      await settings.setDemoMode(true);
      await AuthService.refreshAccount();
      final afterEnterAll = snapshotPrefs(prefs);
      expect(snapshotPrefs(prefs, ignoreDemoFlag: true), beforeSettings);

      await settings.setThemeMode(ThemeMode.light);
      await settings.setRefreshIntervalSeconds(5);
      await settings.setDocumentAutoSave(true);
      await settings.setDocumentDarkPage(false);
      await settings.setPhotoDownloadFormat(PhotoDownloadFormat.original);
      await settings.setDownloadFormat('report.qdoc', CopyFormat.word);
      await settings.setRemoveDownloadLocation(true);
      await settings.setRemoveDownloadCamera(false);
      await settings.setHighContrast(false);
      await settings.applyPhotoMap(
        enabled: false,
        tiles: PhotoMapTileSource.quark,
        customTileUrl: '',
      );
      await settings.setLeftHanded(false);
      await settings.setMusicEqualizer(EqualizerSettings.off);
      await settings.setReplayGainMode(ReplayGainMode.track);
      await settings.setLongAudioSpeed(2.5);
      await settings.setChatVoiceSpeed(2.0);
      await settings.setReadAloudSpeed(2.0);
      await settings.setReadAloudVoiceForLanguage('en', 'voice-demo');
      await settings.setReaderSettings(const ReaderSettings(textSize: 18));
      await settings.setPdfViewSettings(
        Orientation.portrait,
        const PdfViewSettings(),
      );
      await settings.setReaderTipsSeen(false);
      await settings.setPdfReaderTipsSeen(true);
      await settings.setPdfMarginTrim(
        'book-demo',
        PdfMarginTrim(
          odd: const PdfPageBounds(
            left: 0.1,
            top: 0.1,
            right: 0.9,
            bottom: 0.9,
          ),
        ),
      );
      await settings.setPhotoPreviewCacheBytes(
        PhotoDiskCacheConfig.previewBudgetChoices.first,
      );
      await settings.setDefaultCalendarView(CalendarView.day);
      await settings.setDrawerMoreAppsExpanded(false);
      await settings.setDrawerOrder(['music']);
      await settings.setLandingApp('music');
      await settings.setPinnedApps(['music']);
      await settings.setPhotoSort(PhotoSortField.added, PhotoSortOrder.desc);
      await settings.setStackPhotos(true);
      await settings.setAlbumCustomOrder(1, true);
      await settings.unstackPhotos('stack-demo');
      await settings.setPhotoStackPick('stack-demo', 'photo-demo');
      await settings.setFileListColumnVisible(FileListColumn.kind, false);
      await settings.setFileBrowserViewMode(FileBrowserViewMode.list);
      await settings.setLastUploadSerial('serial-demo');
      await settings.setAlbumSort(AlbumSort.oldest);
      await settings.recordKeyedAccount(
        demoUsername,
        auth: true,
        recovery: true,
      );
      await settings.setQuarkThemeColor('pink');
      await settings.setUserThemeColor('lime');
      await settings.acceptTerms();
      await settings.welcomeNewOwner();
      settings.greetSignIn();
      await settings.dismissFilesWelcome();

      // Toggles apply in memory while inside demo mode.
      expect(settings.themeMode.value, ThemeMode.light);
      expect(settings.highContrast.value, isFalse);
      expect(settings.leftHanded.value, isFalse);
      expect(settings.longAudioSpeed.value, 2.5);
      expect(settings.themeColor.value, QuarkThemeColor.lime);
      expect(settings.downloadFormatFor('report.qdoc'), CopyFormat.word);
      expect(settings.readAloudVoiceForLanguage('en'), 'voice-demo');
      expect(settings.readerSettings?.textSize, 18);

      // Zero writes hit SharedPreferences while demoMode.value is true.
      expect(snapshotPrefs(prefs), afterEnterAll);
      expect(snapshotPrefs(prefs, ignoreDemoFlag: true), beforeSettings);

      await settings.setDemoMode(false);

      // SharedPreferences is byte-for-byte identical to before entering demo.
      expect(snapshotPrefs(prefs), beforeAll);

      // Every prior in-memory setting is restored cleanly.
      expect(settings.activeHost, _home);
      expect(settings.username, 'maria');
      expect(settings.themeMode.value, ThemeMode.dark);
      expect(settings.refreshIntervalSeconds, 45);
      expect(settings.documentAutoSave.value, isFalse);
      expect(settings.documentDarkPage.value, isTrue);
      expect(
        settings.photoDownloadFormat.value,
        PhotoDownloadFormat.compatible,
      );
      expect(settings.downloadFormatFor('report.qdoc'), CopyFormat.pdf);
      expect(settings.removeDownloadLocation.value, isFalse);
      expect(settings.removeDownloadCamera.value, isTrue);
      expect(settings.highContrast.value, isTrue);
      expect(settings.photoMapEnabled.value, isTrue);
      expect(settings.photoMapTiles.value, PhotoMapTileSource.custom);
      expect(
        settings.photoMapCustomTileUrl.value,
        'https://tiles.home.local/{z}/{x}/{y}.png',
      );
      expect(settings.leftHanded.value, isTrue);
      expect(settings.musicEqualizer.value, bassy);
      expect(settings.replayGainMode.value, ReplayGainMode.album);
      expect(settings.longAudioSpeed.value, 1.5);
      expect(settings.chatVoiceSpeed.value, 1.5);
      expect(settings.readAloudSpeed.value, 1.25);
      expect(settings.readAloudVoiceForLanguage('en'), 'voice-real');
      expect(settings.readerSettings, realReader);
      expect(settings.pdfViewSettings(Orientation.portrait), realPdfView);
      expect(settings.readerTipsSeen, isTrue);
      expect(settings.pdfReaderTipsSeen, isFalse);
      expect(settings.pdfMarginTrim('book-real'), realTrim);
      expect(settings.pdfMarginTrim('book-demo'), isNull);
      expect(
        settings.photoPreviewCacheBytes.value,
        PhotoDiskCacheConfig.previewBudgetChoices.last,
      );
      expect(settings.defaultCalendarView.value, CalendarView.month);
      expect(settings.drawerMoreAppsExpanded.value, isTrue);
      expect(settings.drawerOrder.value, ['photos', 'files']);
      expect(settings.landingApp.value, 'photos');
      expect(settings.pinnedApps.value, ['photos', 'music']);
      expect(settings.photoSortField.value, PhotoSortField.name);
      expect(settings.photoSortOrder.value, PhotoSortOrder.asc);
      expect(settings.stackPhotos.value, isFalse);
      expect(settings.albumInCustomOrder(7), isTrue);
      expect(settings.unstackedPhotoStacks.value, {'stack-real'});
      expect(settings.photoStackPicks.value, {'stack-real': 'photo-real'});
      expect(
        settings.fileListColumns.value,
        containsAll([
          FileListColumn.kind,
          FileListColumn.modified,
          FileListColumn.size,
        ]),
      );
      expect(settings.fileBrowserViewMode.value, FileBrowserViewMode.grid);
      expect(settings.lastUploadSerial, 'serial-real');
      expect(settings.albumSort.value, AlbumSort.newest);
      expect(settings.hasKeyedAuth('maria', hostAddress: _home), isTrue);
      expect(settings.hasKeyedRecovery('maria', hostAddress: _home), isFalse);
      expect(
        settings.hasKeyedAuth(demoUsername, hostAddress: demoHostAddress),
        isFalse,
      );
      expect(settings.themeColor.value, QuarkThemeColor.violet);
      expect(settings.quarkThemeColor.value, 'lime');
      expect(settings.userThemeColor.value, 'violet');
      expect(settings.hasAcceptedTerms.value, isTrue);
      expect(settings.filesWelcome.value, FilesWelcome.newOwner);
      expect(settings.isAdmin.value, isTrue);
      expect(settings.userId.value, 42);
      expect(settings.avatarUpdatedAt.value, 1700000000);
      expect(settings.shortRecoveryPhrase.value, isTrue);
      expect(settings.apps.value, {'files', 'photos', 'music'});
      expect(settings.grantableApps, {'files', 'photos', 'music', 'calendar'});
    });

    test(
      'relaunching directly into demo mode writes nothing to preferences and '
      'restores saved preferences on exit (#6034)',
      () async {
        await useTestAppSettings(
          hosts: [HostEntry(name: 'Home', hostAddress: _home)],
          preferences: {
            'demoMode': true,
            'themeMode': 'dark',
            'highContrast': true,
            'leftHanded': true,
            'longAudioSpeed': 1.75,
          },
        );
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('personalSettings'), isNull);
        expect(prefs.getString('keyedAccounts'), isNull);

        await AuthService.refreshAccount();
        await settings.setThemeMode(ThemeMode.light);
        await settings.setHighContrast(false);
        await settings.setLeftHanded(false);
        await settings.setLongAudioSpeed(2.0);
        expect(prefs.getString('personalSettings'), isNull);
        expect(prefs.getString('keyedAccounts'), isNull);
        expect(prefs.getString('themeMode'), 'dark');
        expect(prefs.getBool('highContrast'), isTrue);

        await settings.setDemoMode(false);
        expect(settings.themeMode.value, ThemeMode.dark);
        expect(settings.highContrast.value, isTrue);
        expect(settings.leftHanded.value, isTrue);
        expect(settings.longAudioSpeed.value, 1.75);
        expect(settings.userId.value, isNull);
        expect(settings.isAdmin.value, isFalse);
      },
    );
  });

  group('no network', () {
    test('the shared client is the demo one only during the demo', () async {
      await signedInAtHome(demo: true);
      expect(sharedHttpClient, isA<DemoHttpClient>());

      await settings.setDemoMode(false);
      expect(sharedHttpClient, isNot(isA<DemoHttpClient>()));
      resetSharedHttpClient();
    });

    test('the events socket stays closed', () async {
      await signedInAtHome(demo: true);
      final original = EventsService.connectChannel;
      addTearDown(() => EventsService.connectChannel = original);
      var opened = 0;
      EventsService.connectChannel = (uri, {headers}) {
        opened++;
        return original(uri, headers: headers);
      };

      EventsService.instance.start();
      EventsService.instance.stop();

      expect(opened, 0);
    });

    test('no other client in the app can connect', () async {
      await signedInAtHome(demo: true);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) => request.response.close());
      final client = LocalTrustHttpOverrides().createHttpClient(null);
      final url = Uri.parse('http://127.0.0.1:${server.port}/');

      await expectLater(client.getUrl(url), throwsA(isA<SocketException>()));

      await settings.setDemoMode(false);
      final response = await (await client.getUrl(url)).close();
      expect(response.statusCode, 200);
      client.close(force: true);
    });

    test('players open the bundled song', () async {
      await signedInAtHome(demo: true);

      expect(
        FilesService.constructMediaUrl(DemoLibrary.songs.first.file.path),
        Uri.parse('asset:///assets/demo/music/first-light.mp3'),
      );
    });

    test('the connection check finds the demo Quark at home', () async {
      await signedInAtHome(demo: true);
      expect(await AuthService.isReachable(demoHostAddress), isTrue);
      expect(ConnectionController.instance.baseUrl, isNull);
    });
  });

  group('samples', () {
    setUp(() => signedInAtHome(demo: true));

    test('every file is bundled at the size it lists', () async {
      for (final file in DemoLibrary.files) {
        final data = await rootBundle.load(file.asset);
        expect(data.lengthInBytes, file.size, reason: file.path);
      }
    });

    test('Files lists folders, opens them and reads a note', () async {
      final home = homePath(settings.username);
      final root = await FilesService.getFiles(home);
      expect(root.where((n) => n.isDir).map((n) => n.name), {
        'Notes',
        'Photos',
        'Music',
      });
      expect(root.where((n) => !n.isDir).single.name, 'Welcome.md');

      final photos = await FilesService.getFiles('$home/Photos');
      expect(photos, hasLength(12));

      final notes = await FilesService.getFiles('$home/Notes');
      final bytes = await FilesService.downloadFileBytes(notes.first.apiPath);
      expect(utf8.decode(bytes!), startsWith('# Lake trip'));

      expect((await FilesService.statFile('$home/Notes')).isDir, isTrue);
      expect(await FilesService.searchFiles('pancake'), hasLength(1));
      expect((await FilesService.getRecentFiles(limit: 3)), hasLength(3));
      await expectLater(
        FilesService.getFiles('$home/Nowhere'),
        throwsException,
      );
    });

    test('Music lists albums and an album plays in order', () async {
      final albums = await MusicService.listAlbums();
      expect(albums.map((a) => a.title), ['Harbor Mornings', 'Night Market']);
      final tracks = await MusicService.listAlbumTracks(albums.first.key);
      expect(tracks.map((t) => t.title), ['First Light', 'Slow Tide']);
      expect((await MusicService.listArtists()).single.trackCount, 4);
      expect((await MusicService.listGenres()).single.trackCount, 4);
      expect((await MusicService.search('lantern')), hasLength(1));
      expect(await MusicService.listPlaylists(), isEmpty);
    });

    test('Calendar has plans in the current week', () async {
      final now = DateTime.now();
      final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
      final events = await CalendarService.listEvents(
        monday,
        DateTime(monday.year, monday.month, monday.day + 7),
      );
      expect(
        events.map((e) => e.title),
        containsAll(['Pottery class', 'Coffee with Sam', 'Lake trip']),
      );
      expect(events.map((e) => e.title), isNot(contains('Book club')));
    });

    test('a write is refused in words a user can read', () async {
      final refused = sharedHttpClient.delete(
        apiBaseUri.resolve('/api/v1/files'),
      );
      final response = await refused;
      expect(response.statusCode, 403);
      expect(jsonDecode(response.body), {'error': Errors.demoModeReadOnly});
    });
  });
}
