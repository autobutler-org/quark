import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../layout/quark_section.dart';
import '../models/photo_map_tile_source.dart';
import '../theme/quark_tokens.dart';
import 'photo_map_setting/photo_map_custom_url_field.dart';
import 'settings_row.dart';

/// The Settings section for the photo map (#3557, #4277): whether Photos
/// shows its Locations view and the viewer's map preview at all, and where
/// the map's tiles come from. Off, neither shows and no tile is fetched.
/// OpenStreetMap's public servers and a household tile server are opt-ins,
/// each saying what it learns.
///
/// Every value is the caller's: [enabled], [tiles] and [customTileUrl] in,
/// [onEnabledChanged], [onTilesChanged] and [onCustomTileUrlSaved] out. While
/// [openStreetMapAllowed] is false the OpenStreetMap choice is shown but
/// cannot be picked. A null callback disables its control.
///
/// An admin also gets the Quark's defaults, under "For everyone on this
/// Quark": [defaultEnabled], what an account that never chose follows, and
/// [openStreetMapAllowed]. They show when [onDefaultEnabledChanged] or
/// [onOpenStreetMapAllowedChanged] is given.
///
/// [isLoading] shows a loader in place of the controls; [error], when set,
/// is shown above them.
///
/// Keys: `settings_photo_map` on the on/off switch,
/// `settings_photo_map_tiles_<source>` on each tile choice (`quark`,
/// `openStreetMap`, `custom`), `settings_photo_map_manage_offline` on the
/// admin shortcut to Offline map management, `settings_photo_map_custom_url`
/// and `settings_photo_map_custom_url_save` on the tile server's field and
/// button, `settings_photo_map_default_enabled` and
/// `settings_photo_map_osm_allowed` on the admin switches, and
/// `settings_photo_map_error` on the error.
///
/// ```dart
/// PhotoMapSetting(
///   enabled: true,
///   tiles: PhotoMapTileSource.quark,
///   onEnabledChanged: setEnabled,
///   onTilesChanged: setTiles,
///   onCustomTileUrlSaved: setCustomTileUrl,
/// )
/// ```
class PhotoMapSetting extends StatelessWidget {
  /// Creates the section showing [enabled] and [tiles].
  const PhotoMapSetting({
    required this.enabled,
    required this.tiles,
    this.customTileUrl = '',
    this.openStreetMapAllowed = true,
    this.defaultEnabled = true,
    this.onEnabledChanged,
    this.onTilesChanged,
    this.onCustomTileUrlSaved,
    this.onManageOfflineMap,
    this.onDefaultEnabledChanged,
    this.onOpenStreetMapAllowedChanged,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// Whether this account sees its photos on a map.
  final bool enabled;

  /// Where this account's map draws its tiles from.
  final PhotoMapTileSource tiles;

  /// The household tile server's `{z}/{x}/{y}` template, empty when none was
  /// given. Edited while [tiles] is [PhotoMapTileSource.custom].
  final String customTileUrl;

  /// Whether OpenStreetMap's public servers may be picked on this Quark.
  final bool openStreetMapAllowed;

  /// The on/off an account that never chose follows, shown to an admin.
  final bool defaultEnabled;

  /// Called with the new value when the on/off switch is flipped.
  final ValueChanged<bool>? onEnabledChanged;

  /// Called with the tile source picked.
  final ValueChanged<PhotoMapTileSource>? onTilesChanged;

  /// Called with the household tile server's template when it is saved.
  final ValueChanged<String>? onCustomTileUrlSaved;

  /// Called when an admin taps Manage offline map while using maps from this
  /// Quark. Null hides the shortcut.
  final VoidCallback? onManageOfflineMap;

  /// Called when an admin flips the Quark's default on/off. Null, with
  /// [onOpenStreetMapAllowedChanged] null too, hides the defaults.
  final ValueChanged<bool>? onDefaultEnabledChanged;

  /// Called when an admin flips whether OpenStreetMap may be offered.
  final ValueChanged<bool>? onOpenStreetMapAllowedChanged;

  /// Whether the values are still being fetched.
  final bool isLoading;

  /// What went wrong loading or saving, written for a person to read.
  final String? error;

  static String _title(PhotoMapTileSource source) => switch (source) {
    PhotoMapTileSource.quark => 'Map from this Quark',
    PhotoMapTileSource.openStreetMap => 'Map from OpenStreetMap',
    PhotoMapTileSource.custom => 'Map from my own tile server',
  };

  String _subtitle(PhotoMapTileSource source) => switch (source) {
    PhotoMapTileSource.quark =>
      'Nothing leaves your home. Needs a map pack installed on the Quark.',
    PhotoMapTileSource.openStreetMap when !openStreetMapAllowed =>
      'Turned off for this Quark by its admin.',
    PhotoMapTileSource.openStreetMap =>
      'Tells OpenStreetMap which area you are looking at, never where a '
          'photo was taken.',
    PhotoMapTileSource.custom =>
      'Tells that server which area you are looking at.',
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final error = this.error;
    final showsDefaults =
        onDefaultEnabledChanged != null ||
        onOpenStreetMapAllowedChanged != null;
    final onTilesChanged = this.onTilesChanged;
    return QuarkSection(
      title: 'Photo map',
      child: isLoading
          ? const Center(child: QuarkLoader(size: 20))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error != null)
                  Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacingSm),
                    child: Text(
                      error,
                      key: const ValueKey('settings_photo_map_error'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                SettingsRow.toggle(
                  key: const ValueKey('settings_photo_map'),
                  title: const Text('Show photos on a map'),
                  subtitle: const Text(
                    'Adds Locations to Photos, placed by the GPS position '
                    'each photo saved when it was taken. Off, no map is '
                    'shown or downloaded.',
                  ),
                  value: enabled,
                  onChanged: onEnabledChanged,
                ),
                if (enabled) ...[
                  RadioGroup<PhotoMapTileSource>(
                    groupValue: tiles,
                    onChanged: (source) {
                      if (source != null) onTilesChanged?.call(source);
                    },
                    child: Column(
                      children: [
                        for (final source in PhotoMapTileSource.values)
                          RadioListTile<PhotoMapTileSource>(
                            key: ValueKey(
                              'settings_photo_map_tiles_${source.name}',
                            ),
                            contentPadding: EdgeInsets.zero,
                            minTileHeight: kMinInteractiveDimension,
                            minVerticalPadding: tokens.spacingSm,
                            horizontalTitleGap: tokens.spacingSm,
                            value: source,
                            enabled:
                                onTilesChanged != null &&
                                (source != PhotoMapTileSource.openStreetMap ||
                                    openStreetMapAllowed),
                            title: Text(
                              _title(source),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              _subtitle(source),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: tokens.mutedForeground,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (tiles == PhotoMapTileSource.quark &&
                      onManageOfflineMap != null)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton(
                        key: const ValueKey(
                          'settings_photo_map_manage_offline',
                        ),
                        onPressed: onManageOfflineMap,
                        child: const Text('Manage offline map'),
                      ),
                    ),
                  if (tiles == PhotoMapTileSource.custom)
                    PhotoMapCustomUrlField(
                      value: customTileUrl,
                      onSaved: onCustomTileUrlSaved,
                    ),
                ],
                if (showsDefaults) ...[
                  SizedBox(height: tokens.spacingMd),
                  Text(
                    'For everyone on this Quark',
                    style: theme.textTheme.titleSmall,
                  ),
                  SettingsRow.toggle(
                    key: const ValueKey('settings_photo_map_default_enabled'),
                    title: const Text('Show photos on a map by default'),
                    subtitle: const Text(
                      'What an account that has not chosen gets. Each '
                      "person's own choice wins.",
                    ),
                    value: defaultEnabled,
                    onChanged: onDefaultEnabledChanged,
                  ),
                  const Divider(height: 1),
                  SettingsRow.toggle(
                    key: const ValueKey('settings_photo_map_osm_allowed'),
                    title: const Text('Offer maps from OpenStreetMap'),
                    subtitle: const Text(
                      'Off, everyone gets maps from this Quark or their own '
                      'tile server, and nobody can pick OpenStreetMap.',
                    ),
                    value: openStreetMapAllowed,
                    onChanged: onOpenStreetMapAllowedChanged,
                  ),
                ],
              ],
            ),
    );
  }
}
