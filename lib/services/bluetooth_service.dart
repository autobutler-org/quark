import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/bluetooth_status.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';

/// The admin-only Bluetooth speaker API, `/api/v1/system/bluetooth/*`
/// (#5465, #5466), behind the Display speaker screen.
///
/// Every failure is a bare `ApiException`: the Quark's own error text can
/// carry BlueZ names, so the screen turns the status into a sentence with
/// `Errors.bluetooth`.
class BluetoothService with AuthenticatedService {
  BluetoothService._();
  static final BluetoothService instance = BluetoothService._();

  /// The URI of [path] under the Bluetooth API.
  ///
  /// api: none
  static Uri _uri(String path) =>
      apiBaseUri.resolve('$apiBasePath/system/bluetooth$path');

  /// Whether the Quark can manage speakers, the scan running, and the
  /// speakers it knows.
  ///
  /// api: GET /api/v1/system/bluetooth
  static Future<BluetoothStatus> status() async {
    final response = await instance.authenticatedGet(_uri(''));
    _check(response, 'load Bluetooth status');
    return BluetoothStatus.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Starts a 30-second scan for speakers.
  ///
  /// api: POST /api/v1/system/bluetooth/scan
  static Future<void> scan() async {
    _check(await instance.authenticatedPost(_uri('/scan')), 'scan');
  }

  /// Pairs, trusts and connects the speaker at [address].
  ///
  /// api: POST /api/v1/system/bluetooth/pair
  static Future<void> pair(String address) async {
    final response = await instance.authenticatedPost(
      _uri('/pair'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'address': address}),
    );
    _check(response, 'pair');
  }

  /// Plays the 1-second chime on the display's connected speaker.
  ///
  /// api: POST /api/v1/system/bluetooth/chime
  static Future<void> chime() async {
    _check(await instance.authenticatedPost(_uri('/chime')), 'chime');
  }

  /// Forgets the speaker at [address] and its link keys.
  ///
  /// api: DELETE /api/v1/system/bluetooth/devices/{address}
  static Future<void> forget(String address) async {
    final response = await instance.authenticatedDelete(
      _uri('/devices/${Uri.encodeComponent(address)}'),
    );
    _check(response, 'forget');
  }

  static void _check(http.Response response, String context) =>
      throwUnlessOk(response, 'bluetooth $context', serverText: false);
}
