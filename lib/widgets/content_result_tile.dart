import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/content_search_service.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/doc_sheet_tile.dart';

/// One full-text search hit in the docs, sheets or slides list, drawn as the same
/// [DocSheetTile] a filename match gets (#2272).
///
/// The hit's own extension decides its icon and which editor it opens when
/// [grantedApps] (defaulting to [AppSettings.effectiveApps]) holds that app,
/// falling back to the generic viewer when the account holds [AppId.files], or
/// null when neither is granted (#2259, #4119).
class ContentResultTile extends StatelessWidget {
  final ContentSearchResult result;

  /// The hit carries only a serial, so the body supplies the device's name.
  final String deviceName;
  final bool showDevice;

  const ContentResultTile({
    required this.result,
    required this.deviceName,
    required this.showDevice,
    super.key,
  });

  /// The editor URL [result] opens at, picked by its extension when granted
  /// in [grantedApps] (defaulting to [AppSettings.effectiveApps]), or the
  /// generic `/view` URL when [AppId.files] is granted, or null when neither
  /// is granted (#4119). [from] is the list showing the hit, which is where
  /// closing the editor returns (#2403).
  static String? routeFor(
    ContentSearchResult result, {
    String? from,
    Set<String>? grantedApps,
  }) {
    final apps = grantedApps ?? AppSettings.instance.effectiveApps;
    final path = result.relPath;
    final serial = result.deviceSerial;
    if (DocSheetTile.isSheet(path)) {
      if (apps.contains(AppId.sheets)) {
        return AppRoutes.sheetFile(path, serial: serial, from: from);
      }
    } else if (DocSheetTile.isSlides(path)) {
      if (apps.contains(AppId.slides)) {
        return AppRoutes.slideFile(path, serial: serial, from: from);
      }
    } else if (apps.contains(AppId.docs)) {
      return AppRoutes.docFile(path, serial: serial, from: from);
    }
    return apps.contains(AppId.files)
        ? AppRoutes.viewFilePath(path, serial: serial, from: from)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    return DocSheetTile(
      relPath: result.relPath,
      deviceName: deviceName,
      showDevice: showDevice,
      snippet: result.plainSnippet,
      onTap: () {
        final route = routeFor(
          result,
          from: GoRouterState.of(context).matchedLocation,
        );
        if (route != null) {
          unawaited(openFilePage(GoRouter.of(context), route));
        }
      },
    );
  }
}
