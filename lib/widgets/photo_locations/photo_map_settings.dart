import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_map_settings_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings › General › Photo map (#3557, #4277): the package's
/// [PhotoMapSetting] fed from a [PhotoMapSettingsController], so the
/// account's choices follow it to every device. An admin also gets the
/// Quark's defaults, which an account that never chose follows.
///
/// App-coupled: it drives the controller, which calls `SettingsService` and
/// hands the photo map the account gets to [AppSettings], and it reads
/// [AppSettings.isAdmin]. Shown while signed in, since the setting belongs
/// to the account.
///
/// Keys: those of [PhotoMapSetting].
///
/// ```dart
/// if (signedIn) const PhotoMapSettings()
/// ```
class PhotoMapSettings extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const PhotoMapSettings({this.controller, this.onManageOfflineMap, super.key});

  /// The setting; a new [PhotoMapSettingsController] when null.
  final PhotoMapSettingsController? controller;

  /// Opens Offline map management in Maintenance for admins. Null hides it.
  final VoidCallback? onManageOfflineMap;

  @override
  State<PhotoMapSettings> createState() => PhotoMapSettingsState();
}

/// The state of [PhotoMapSettings]: the controller it made, if it made one.
class PhotoMapSettingsState extends State<PhotoMapSettings> {
  late final PhotoMapSettingsController _controller =
      widget.controller ?? PhotoMapSettingsController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = AppSettings.instance.isAdmin;
    return ListenableBuilder(
      listenable: Listenable.merge([_controller, isAdmin]),
      builder: (context, _) {
        final c = _controller;
        final error = c.error;
        final admin = isAdmin.value;
        return PhotoMapSetting(
          isLoading: c.isLoading,
          error: error == null ? null : Errors.message(error, c.errorAction),
          enabled: c.enabled,
          tiles: c.tiles,
          customTileUrl: c.customTileUrl,
          openStreetMapAllowed: c.defaults.openStreetMapAllowed,
          defaultEnabled: c.defaults.enabled,
          onEnabledChanged: c.setEnabled,
          onTilesChanged: c.setTiles,
          onCustomTileUrlSaved: c.setCustomTileUrl,
          onManageOfflineMap: admin ? widget.onManageOfflineMap : null,
          onDefaultEnabledChanged: admin ? c.setDefaultEnabled : null,
          onOpenStreetMapAllowedChanged: admin
              ? c.setOpenStreetMapAllowed
              : null,
        );
      },
    );
  }
}
