import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/demo_library.dart';
import 'package:quark/services/demo_quark.dart';
import 'package:quark/utils/error_text.dart';

/// Stands in for the Quark in demo mode (#5668): answers the app's requests
/// from [DemoLibrary] and never opens a connection.
///
/// `buildLocalTrustHttpClient` hands it out for [demoHostAddress], so every
/// service works against it unchanged. Reads the demo has no sample for are a
/// 404, and every write but the account's own settings is a 403 carrying
/// [Errors.demoModeReadOnly].
class DemoHttpClient extends http.BaseClient {
  /// Creates the client. [now] places the sample calendar.
  DemoHttpClient({DateTime Function() now = DateTime.now}) : _now = now;

  final DateTime Function() _now;

  /// api: none
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final sent = await request.finalize().toBytes();
    if (request.method == 'PUT' &&
        request.url.path == '$apiBasePath/settings/me') {
      // How the app looks and behaves is the visitor's to try; the answer says
      // it was saved, and nothing keeps it.
      return _answer(request, sent, type: 'application/json; charset=utf-8');
    }
    if (request.method != 'GET' && request.method != 'HEAD') {
      return _json(request, {'error': Errors.demoModeReadOnly}, status: 403);
    }
    final url = request.url;
    final path = url.path.startsWith(apiBasePath)
        ? Uri.decodeComponent(url.path.substring(apiBasePath.length))
        : url.path;
    final asset = switch (path) {
      '/files/download' => DemoLibrary.assetFor(
        url.queryParameters['filePath'] ?? '',
      ),
      _ when path.startsWith('/thumbnails/') => _picture(
        path.substring('/thumbnails/'.length),
      ),
      _ => null,
    };
    if (asset != null) return _asset(request, asset);
    final body = _read(path, url.queryParameters);
    return body == null
        ? _json(request, {'error': 'not found'}, status: 404)
        : _json(request, body);
  }

  /// The JSON answer to a GET of [path], or null for one with no sample.
  Object? _read(String path, Map<String, String> query) => switch (path) {
    '/auth/status' => {
      'setupComplete': true,
      'username': demoUsername,
      'userId': 1,
      'isAdmin': false,
      'apps': demoApps,
      'grantableApps': demoApps,
    },
    '/health' => {
      'healthy': true,
      'diskPercent': 16.4,
      'diskUsedBytes': _usedBytes,
      'diskTotalBytes': _totalBytes,
    },
    '/access/mine' => {'items': const <Object>[]},
    '/playback/in-progress' => const <Object>[],
    '/settings/public' || '/settings/me' => const <String, Object>{},
    '/settings/features' => {'features': const <Object>[]},
    // The map's tiles would need a network.
    '/settings/photo-map' => {'enabled': false},
    '/settings/remote-access' => {'available': false},
    '/files' => _folder(query['rootDir'] ?? ''),
    '/files/recent' => _recent(int.tryParse(query['limit'] ?? '') ?? 20),
    '/files/search' => _search(query['query'] ?? ''),
    '/files/by-type' => const <Object>[],
    '/files/stat' => _stat(query['filePath'] ?? ''),
    '/storage/devices/status' => {
      'devices': [
        {
          'name': _deviceName,
          'isInternal': true,
          'isEnabled': true,
          'totalBytes': _totalBytes,
          'usedBytes': _usedBytes,
          'availableBytes': _totalBytes - _usedBytes,
        },
      ],
    },
    '/calendar/events' => {'events': _events(query)},
    '/calendar/events/search' => {
      'results': const <Object>[],
      'holidays': const <Object>[],
    },
    '/calendar/holidays' => {'holidays': const <Object>[]},
    '/calendar/followed' => {'calendars': const <Object>[]},
    '/calendar/people' => {
      'people': [
        {'id': 1, 'username': demoUsername, 'colorIndex': 0},
      ],
    },
    '/music/status' => {'trackCount': DemoLibrary.songs.length},
    '/music/tracks' => _page('tracks', [
      for (final song in DemoLibrary.songs)
        if (_matches(song, query)) _track(song),
    ], query),
    '/music/albums' => _page('albums', _albums(), query),
    '/music/artists' => _page('artists', _artists(), query),
    '/music/genres' => {'genres': _genres()},
    '/music/search' => {
      'results': [
        for (final song in DemoLibrary.songs)
          if (_songText(song).contains((query['q'] ?? '').trim().toLowerCase()))
            {'track': _track(song), 'snippet': ''},
      ],
    },
    '/music/composers' ||
    '/music/works' ||
    '/music/history' ||
    '/music/playlists' ||
    '/music/lyrics' ||
    '/music/gain' => const <String, Object>{},
    _ => null,
  };

  static const String _deviceName = 'Demo Quark';
  static const int _totalBytes = 1000000000000;
  static const int _usedBytes = 164000000000;

  static Map<String, Object> _node(
    String path, {
    required bool isDir,
    int size = 0,
    DateTime? modified,
  }) => {
    'name': path.split('/').last,
    'size': size,
    'isDir': isDir,
    'deviceName': _deviceName,
    'devicePath': '',
    'deviceSerial': '',
    'dirPath': path,
    'fileType': isDir ? 'folder' : 'generic',
    'modifiedAt': ?modified?.toIso8601String(),
  };

  static Map<String, Object> _fileNode(DemoFile file) =>
      _node(file.path, isDir: false, size: file.size, modified: file.modified);

  static String _trim(String path) =>
      path.replaceAll(RegExp(r'^/+|/+$'), '').trim();

  /// The files and folders directly in [path], or null when it is no folder.
  static List<Object>? _folder(String path) {
    final folder = _trim(path);
    final prefix = folder.isEmpty ? '' : '$folder/';
    final inside = [
      for (final file in DemoLibrary.files)
        if (file.path.startsWith(prefix)) file,
    ];
    if (inside.isEmpty) return null;
    final folders = {
      for (final file in inside)
        if (file.path.indexOf('/', prefix.length) case final end when end > 0)
          file.path.substring(0, end),
    };
    return [
      for (final path in folders) _node(path, isDir: true),
      for (final file in inside)
        if (!file.path.substring(prefix.length).contains('/')) _fileNode(file),
    ];
  }

  static List<Object> _recent(int limit) {
    final files = [...DemoLibrary.files]
      ..sort((a, b) => b.modified.compareTo(a.modified));
    return [for (final file in files.take(limit)) _fileNode(file)];
  }

  static List<Object> _search(String query) => [
    for (final file in DemoLibrary.files)
      if (file.path.toLowerCase().contains(query.trim().toLowerCase()))
        _fileNode(file),
  ];

  static Object? _stat(String path) {
    final name = _trim(path);
    final isFile = DemoLibrary.assetFor(name) != null;
    if (!isFile && _folder(name) == null) return null;
    return {
      'name': name.split('/').last,
      'isDir': !isFile,
      'fileType': isFile ? 'generic' : 'folder',
    };
  }

  /// The events a listing of `from` to `to` holds: those overlapping it, and
  /// every series that starts before it ends.
  List<Object> _events(Map<String, String> query) {
    final from = DateTime.tryParse(query['from'] ?? '');
    final to = DateTime.tryParse(query['to'] ?? '');
    return [
      for (final event in DemoLibrary.calendarEvents(_now()))
        if ((to == null ||
                DateTime.parse(event['start']! as String).isBefore(to)) &&
            (from == null ||
                event['repeat'] != '' ||
                DateTime.parse(event['end']! as String).isAfter(from)))
          event,
    ];
  }

  static Map<String, Object> _track(DemoSong song) => {
    'relPath': song.file.path,
    'serial': '',
    'title': song.title,
    'artist': song.artist,
    'albumArtist': song.artist,
    'album': song.album,
    'albumKey': song.album,
    'genre': song.genre,
    'trackNo': song.trackNo,
    'year': song.year,
    'durationMs': DemoLibrary.songDurationMs,
  };

  static bool _matches(DemoSong song, Map<String, String> query) =>
      (query['albumKey'] ?? song.album) == song.album &&
      (query['artist'] ?? song.artist) == song.artist &&
      (query['genre'] ?? song.genre) == song.genre &&
      !query.containsKey('workKey') &&
      !query.containsKey('recordingKey') &&
      !query.containsKey('composer');

  static String _songText(DemoSong song) =>
      '${song.title} ${song.artist} ${song.album}'.toLowerCase();

  static List<Object> _albums() => [
    for (final album in {for (final song in DemoLibrary.songs) song.album})
      {
        'albumKey': album,
        'title': album,
        'albumArtist': DemoLibrary.songs.first.artist,
        'trackCount': DemoLibrary.songs.where((s) => s.album == album).length,
        'year': DemoLibrary.songs.first.year,
      },
  ];

  static List<Object> _artists() => [
    {
      'name': DemoLibrary.songs.first.artist,
      'albumCount': _albums().length,
      'trackCount': DemoLibrary.songs.length,
    },
  ];

  static List<Object> _genres() => [
    {
      'name': DemoLibrary.songs.first.genre,
      'trackCount': DemoLibrary.songs.length,
    },
  ];

  /// One page of [items] under [key], cut by the query's offset.
  static Map<String, Object> _page(
    String key,
    List<Object> items,
    Map<String, String> query,
  ) => {
    key: items.skip(int.tryParse(query['offset'] ?? '') ?? 0).toList(),
    'total': items.length,
  };

  /// The asset for [path] when it is a picture; only those have thumbnails.
  static String? _picture(String path) {
    final asset = DemoLibrary.assetFor(path);
    return asset != null && asset.endsWith('.jpg') ? asset : null;
  }

  static Future<http.StreamedResponse> _asset(
    http.BaseRequest request,
    String asset,
  ) async {
    final data = await rootBundle.load(asset);
    return _answer(
      request,
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      type: switch (asset.split('.').last) {
        'jpg' => 'image/jpeg',
        'mp3' => 'audio/mpeg',
        _ => 'text/markdown; charset=utf-8',
      },
    );
  }

  static http.StreamedResponse _json(
    http.BaseRequest request,
    Object body, {
    int status = 200,
  }) => _answer(
    request,
    utf8.encode(jsonEncode(body)),
    type: 'application/json; charset=utf-8',
    status: status,
  );

  static http.StreamedResponse _answer(
    http.BaseRequest request,
    Uint8List bytes, {
    required String type,
    int status = 200,
  }) => http.StreamedResponse(
    Stream.value(bytes),
    status,
    contentLength: bytes.length,
    request: request,
    headers: {'content-type': type},
  );
}
