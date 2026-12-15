import 'dart:convert';

import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';

/// The Quark's server identity API, `/api/v0/identity` (#3217).
///
/// The Quark's answers here are diagnostics, never copy for a user, so every
/// failure is a bare `ApiException` and the page words it with `Errors`.
class IdentityService with AuthenticatedService {
  IdentityService._();
  static final IdentityService instance = IdentityService._();

  /// The Quark's home address, its ID and the pairing link Settings shows
  /// under Connect a device.
  ///
  /// api: GET /api/v0/identity/connect
  static Future<QuarkConnectInfo> getConnectInfo() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('/api/v0/identity/connect'),
    );
    throwUnlessOk(response, 'load how to connect', serverText: false);
    return QuarkConnectInfo.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }
}
