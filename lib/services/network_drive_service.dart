import 'dart:convert';

import 'package:quark/models/network_drive_models.dart';
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';

/// Reads the network drive's setup info and lets an admin turn the drive on
/// and off (#5442). Its device passwords go through `OpdsSetupService` with
/// the [readWriteScope] and [readScope] scopes.
class NetworkDriveService with AuthenticatedService {
  NetworkDriveService._();

  /// The shared singleton carrying authenticated request helpers.
  static final NetworkDriveService instance = NetworkDriveService._();

  /// Scope of a device password that may view and change files.
  static const String readWriteScope = 'dav:read-write';

  /// Scope of a device password that may only view files.
  static const String readScope = 'dav:read';

  /// Fetches whether the network drive is on, the caller's username, the
  /// server addresses and the attached USB drives. Needs the Files app.
  ///
  /// api: GET /api/v1/webdav/info
  static Future<NetworkDriveInfo> getInfo() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/webdav/info'),
    );
    throwUnlessOk(response, 'load network drive info', serverText: false);
    return NetworkDriveInfo.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// [getInfo] in the shape the connected-apps card reads: one full address
  /// per server, ending in the internal drive's path.
  ///
  /// api: GET /api/v1/webdav/info
  static Future<OpdsSetupInfo> getSetupInfo() async {
    final info = await getInfo();
    return OpdsSetupInfo(
      catalogPath: info.filesPath,
      scope: readWriteScope,
      username: info.username,
      addresses: [
        for (final address in info.addresses)
          OpdsCatalogAddress(
            kind: address.kind,
            label: address.label,
            url: '${address.origin}${info.filesPath}',
          ),
      ],
      guides: const [],
      tlsNote: '',
    );
  }

  /// Turns the network drive on or off for the whole Quark and returns the
  /// value the Quark kept. Admin only.
  ///
  /// api: PUT /api/v1/settings/network-drive
  static Future<bool> setEnabled(bool enabled) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/settings/network-drive'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'enabled': enabled}),
    );
    throwUnlessOk(response, 'change the network drive', serverText: false);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return body['enabled'] as bool? ?? enabled;
  }
}
