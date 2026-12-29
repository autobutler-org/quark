import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Registration answer returned once by `PUT /api/v1/push/tokens` (#5526).
@immutable
class PushRegistration {
  /// Creates a push registration result.
  const PushRegistration({
    required this.deviceId,
    required this.platform,
    required this.wakeToken,
  });

  /// Stable device identifier registered with the Quark.
  final String deviceId;

  /// Registered push platform (`ios` or `macos`).
  final String platform;

  /// Narrow read-only secret accepted solely by `GET /api/v1/push/wake-summary`.
  final String wakeToken;
}

/// Push relay configuration status from `GET /api/v1/push/status`.
@immutable
class PushStatus {
  /// Creates a push status value.
  const PushStatus({
    required this.relayConfigured,
    required this.registeredDevices,
  });

  /// Whether this Quark has a push wake relay configured.
  final bool relayConfigured;

  /// Number of devices currently registered for this account.
  final int registeredDevices;
}

/// Calls `/api/v1/push/*` for zero-knowledge APNs wake token registration
/// (#5523, #5526).
class PushService with AuthenticatedService {
  static final PushService _instance = PushService._();
  PushService._();
  static PushService get instance => _instance;

  /// Registers or refreshes this iPhone's or Mac's APNs token and returns a fresh
  /// narrow [PushRegistration.wakeToken] for the `NotificationServiceExtension`.
  ///
  /// api: PUT /api/v1/push/tokens
  static Future<PushRegistration> registerToken({
    required String deviceId,
    required String token,
    bool sandbox = false,
  }) async {
    final platform = defaultTargetPlatform == TargetPlatform.macOS
        ? 'macos'
        : 'ios';
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/push/tokens'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceId': deviceId,
        'platform': platform,
        'token': token,
        'sandbox': sandbox,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to register push token');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid push registration response');
    }
    final wakeToken = decoded['wakeToken'];
    if (wakeToken is! String || wakeToken.isEmpty) {
      throw const FormatException('Missing wakeToken in push registration');
    }
    return PushRegistration(
      deviceId: decoded['deviceId'] as String? ?? deviceId,
      platform: decoded['platform'] as String? ?? platform,
      wakeToken: wakeToken,
    );
  }

  /// Removes [deviceId]'s registered APNs token and immediately invalidates its
  /// wake secret on the Quark.
  ///
  /// api: DELETE /api/v1/push/tokens/{deviceId}
  static Future<void> unregisterToken(String deviceId) async {
    final encoded = Uri.encodeComponent(deviceId);
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/push/tokens/$encoded'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        response.statusCode,
        'Failed to unregister push token',
      );
    }
  }

  /// Fetches push relay availability and registered device count without
  /// exposing raw tokens.
  ///
  /// api: GET /api/v1/push/status
  static Future<PushStatus> status() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/push/status'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to read push status');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid push status response');
    }
    return PushStatus(
      relayConfigured: decoded['relayConfigured'] == true,
      registeredDevices: (decoded['registeredDevices'] as num?)?.toInt() ?? 0,
    );
  }
}
