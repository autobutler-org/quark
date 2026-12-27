import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/connection_controller.dart';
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
