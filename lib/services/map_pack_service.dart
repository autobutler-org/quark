import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// One region's offline map as the Quark's map catalog lists it (#4278).
class MapPack {
  /// Creates a pack.
  const MapPack({
    required this.id,
    required this.name,
    required this.description,
    required this.version,
    required this.bytes,
    required this.maxZoom,
  });

  /// Parses one entry of `packs`.
  factory MapPack.fromJson(Map<String, dynamic> json) => MapPack(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    description: json['description'] as String? ?? '',
    version: json['version'] as String? ?? '',
    bytes: json['bytes'] as int? ?? 0,
    maxZoom: json['maxZoom'] as int? ?? 0,
  );

  /// The id the install call names.
  final String id;

  /// The region, such as "Western Europe".
  final String name;

  /// What it covers and how closely.
  final String description;

  /// Changes whenever the pack is rebuilt.
  final String version;

  /// The download's size.
  final int bytes;

  /// The deepest zoom level it holds.
  final int maxZoom;
}

/// The offline map installed on the Quark.
class InstalledMapPack {
  /// Creates the record.
  const InstalledMapPack({
    required this.id,
    required this.name,
    required this.version,
    required this.bytes,
    required this.tiles,
    this.installedAt,
  });

  /// Parses `installed`.
  factory InstalledMapPack.fromJson(Map<String, dynamic> json) {
    final installedAt = DateTime.tryParse(json['installedAt'] as String? ?? '');
    return InstalledMapPack(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      version: json['version'] as String? ?? '',
      bytes: json['bytes'] as int? ?? 0,
      tiles: json['tiles'] as int? ?? 0,
      // Go writes year 1 for a map someone put on the Quark by hand.
      installedAt: installedAt == null || installedAt.year < 2000
          ? null
          : installedAt,
    );
  }

  /// The catalog id; empty for a map put on the Quark by hand.
  final String id;

  /// The region; empty for a map put on the Quark by hand.
  final String name;

  /// The catalog version it was installed at.
  final String version;

  /// The size of the download it came from.
  final int bytes;

  /// How many map tiles it holds.
  final int tiles;

  /// When it was installed, or null for a map put there by hand.
  final DateTime? installedAt;

  /// Whether this map came from the catalog rather than by hand.
  bool get isFromCatalog => id.isNotEmpty;
}

/// The catalog of maps an admin can install, with the installed one.
class MapPackCatalog {
  /// Creates a catalog.
  const MapPackCatalog({required this.packs, this.installed});

  /// The regions on offer, in the catalog's order.
  final List<MapPack> packs;

  /// The installed map, or null when there is none.
  final InstalledMapPack? installed;
}

/// The offline map tile pack API (#4278). Reading which map is installed
/// is open to everyone; listing the catalog, installing and removing are
/// admin-only, and a non-admin gets a 403.
class MapPackService with AuthenticatedService {
  MapPackService._();

  /// The shared service.
  static final MapPackService instance = MapPackService._();

  /// The installed map, or null when there is none.
  ///
  /// api: GET /api/v1/photos/map-pack
  static Future<InstalledMapPack?> fetchInstalled() async {
    final body = _read(
      await instance.authenticatedGet(
        apiBaseUri.resolve('$apiBasePath/photos/map-pack'),
      ),
      'load the offline map status',
    );
    return _installed(body['installed']);
  }

  /// The catalog and the installed map. Throws a [MessageException] when the
  /// Quark cannot reach the catalog.
  ///
  /// api: GET /api/v1/photos/map-packs
  static Future<MapPackCatalog> fetchCatalog() async {
    final body = _read(
      await instance.authenticatedGet(
        apiBaseUri.resolve('$apiBasePath/photos/map-packs'),
      ),
      'load the map catalog',
    );
    final packs = body['packs'];
    return MapPackCatalog(
      packs: [
        if (packs is List)
          for (final p in packs)
            if (p is Map<String, dynamic>) MapPack.fromJson(p),
      ],
      installed: _installed(body['installed']),
    );
  }

  /// Queues the download of [packId] and returns the job's id. Its progress
  /// is a `map-pack-install` job.
  ///
  /// api: POST /api/v1/photos/map-pack
  static Future<int> install(String packId) async {
    final body = _read(
      await instance.authenticatedPost(
        apiBaseUri.resolve('$apiBasePath/photos/map-pack'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'packId': packId}),
      ),
      'download the map',
    );
    final jobId = body['jobId'];
    if (jobId is! int) throw const FormatException('Invalid install answer');
    return jobId;
  }

  /// Deletes the installed map.
  ///
  /// api: DELETE /api/v1/photos/map-pack
  static Future<void> remove() async {
    _read(
      await instance.authenticatedDelete(
        apiBaseUri.resolve('$apiBasePath/photos/map-pack'),
      ),
      'remove the map',
    );
  }

  static InstalledMapPack? _installed(Object? raw) =>
      raw is Map<String, dynamic> ? InstalledMapPack.fromJson(raw) : null;

  static Map<String, dynamic> _read(http.Response response, String context) {
    final status = response.statusCode;
    // 503 is the catalog out of reach, not the Quark being busy.
    if (status == 503) {
      throw const MessageException(Errors.mapCatalogUnreachable);
    }
    if (status < 200 || status >= 300) throw ApiException(status, context);
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw const FormatException('Invalid map pack answer');
    }
    return body;
  }
}
