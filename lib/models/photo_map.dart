import 'package:quark_widgets/quark_widgets.dart' show PhotoMapTileSource;

/// What an admin decided about the photo map for the whole Quark (#4277):
/// [enabled], the on/off an account that never chose follows, and
/// [openStreetMapAllowed], whether OpenStreetMap's public tile servers may be
/// offered at all. Both are on until an admin sets them.
class PhotoMapDefaults {
  /// Creates the defaults.
  const PhotoMapDefaults({
    this.enabled = true,
    this.openStreetMapAllowed = true,
  });

  /// Reads the `defaults` object of `GET /settings/photo-map`, or the body of
  /// `PUT /settings/photo-map`. A missing field is the Quark's own default.
  factory PhotoMapDefaults.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    return PhotoMapDefaults(
      enabled: map['enabled'] is bool ? map['enabled'] as bool : true,
      openStreetMapAllowed: map['openStreetMapAllowed'] is bool
          ? map['openStreetMapAllowed'] as bool
          : true,
    );
  }

  /// Whether an account that never chose sees its photos on a map.
  final bool enabled;

  /// Whether OpenStreetMap's public tile servers may be offered.
  final bool openStreetMapAllowed;

  /// The body `PUT /settings/photo-map` takes.
  Map<String, Object> toJson() => {
    'enabled': enabled,
    'openStreetMapAllowed': openStreetMapAllowed,
  };
}

/// The photo map an account gets (#4277), as `GET /settings/photo-map`
/// answers: its own choices with the Quark's [defaults] applied. [tiles] is
/// already [PhotoMapTileSource.quark] where the account's choice cannot be
/// honored, as for OpenStreetMap an admin forbade.
class PhotoMap {
  /// Creates the resolved photo map.
  const PhotoMap({
    required this.enabled,
    required this.tiles,
    this.customTileUrl = '',
    this.defaults = const PhotoMapDefaults(),
  });

  /// Reads the body of `GET /settings/photo-map`.
  factory PhotoMap.fromJson(Map<String, dynamic> json) => PhotoMap(
    enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
    tiles: PhotoMapTileSource.parse(json['tiles']) ?? PhotoMapTileSource.quark,
    customTileUrl: json['customTileUrl'] is String
        ? json['customTileUrl'] as String
        : '',
    defaults: PhotoMapDefaults.fromJson(json['defaults']),
  );

  /// Whether Photos shows the map at all.
  final bool enabled;

  /// Where the map draws its tiles from.
  final PhotoMapTileSource tiles;

  /// The account's own tile server, or empty.
  final String customTileUrl;

  /// What an admin set for the whole Quark.
  final PhotoMapDefaults defaults;
}

/// An account's own photo map choices as `/settings/me` holds them (#4277),
/// each null when the account never chose and the Quark's default applies.
class PhotoMapChoice {
  /// Creates the choices.
  const PhotoMapChoice({this.enabled, this.tiles, this.customTileUrl});

  /// Reads the photo map fields of `GET /settings/me`.
  factory PhotoMapChoice.fromSettings(Map<String, dynamic> settings) =>
      PhotoMapChoice(
        enabled: settings[enabledKey] is bool
            ? settings[enabledKey] as bool
            : null,
        tiles: PhotoMapTileSource.parse(settings[tilesKey]),
        customTileUrl: settings[customTileUrlKey] is String
            ? settings[customTileUrlKey] as String
            : null,
      );

  /// The `/settings/me` field names.
  static const enabledKey = 'photoMapEnabled';
  static const tilesKey = 'photoMapTiles';
  static const customTileUrlKey = 'photoMapCustomTileUrl';

  /// The account's on/off, or null.
  final bool? enabled;

  /// The account's tile source, or null.
  final PhotoMapTileSource? tiles;

  /// The account's tile server template, or null.
  final String? customTileUrl;
}
