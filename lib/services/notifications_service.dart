import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';

/// Notification toggles and quiet hours read from `/api/v1/settings/me`.
@immutable
class NotificationPreferences {
  /// Creates notification preferences.
  const NotificationPreferences({
    this.disabled = const {},
    this.quietHours = const NotificationQuietHours(),
  });

  /// Notification type wire keys turned off by the account.
  final Set<String> disabled;

  /// Quiet hours configuration for suppressing feed notifications.
  final NotificationQuietHours quietHours;
}

/// Calls `GET /api/v1/notifications` for the account's current notifications,
/// and reads and writes which types the account turned off and quiet hours,
/// which live in its own settings (`/api/v1/settings/me`, through [SettingsService]).
class NotificationsService with AuthenticatedService {
  static final NotificationsService _instance = NotificationsService._();
  NotificationsService._();
  static NotificationsService get instance => _instance;

  static const _disabledKey = 'disabledNotifications';
  static const _quietHoursKey = 'notificationQuietHours';

  /// The account's current notifications and when to ask again. An entry of
  /// a type this app does not know is left out.
  ///
  /// api: GET /api/v1/notifications
  static Future<NotificationList> list() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/notifications'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to list notifications');
    }
    final decoded = jsonDecode(response.body);
    final entries = decoded is Map ? decoded['notifications'] : null;
    if (entries is! List) {
      throw const FormatException('Invalid notifications response format');
    }
    final refreshAt = decoded['refreshAt'];
    return NotificationList(
      [for (final entry in entries) ?AppNotification.tryFromJson(entry)],
      refreshAt: refreshAt is String
          ? DateTime.tryParse(refreshAt)?.toLocal()
          : null,
    );
  }

  /// Reads both disabled notification types and quiet hours in one request.
  static Future<NotificationPreferences> preferences() async {
    final settings = await SettingsService.getMySettings();
    return NotificationPreferences(
      disabled: _disabledIn(settings),
      quietHours: NotificationQuietHours.fromJson(settings[_quietHoursKey]),
    );
  }

  /// The types the account turned off, as the API spells them. Kept as
  /// strings so a type this app does not know survives a save.
  static Future<Set<String>> disabledTypes() async =>
      _disabledIn(await SettingsService.getMySettings());

  /// Quiet hours stored for the account.
  static Future<NotificationQuietHours> quietHours() async =>
      NotificationQuietHours.fromJson(
        (await SettingsService.getMySettings())[_quietHoursKey],
      );

  /// Saves quiet hours for the account while preserving all other settings.
  static Future<NotificationQuietHours> setQuietHours(
    NotificationQuietHours hours,
  ) async {
    final saved = await SettingsService.updateMySettings(
      (current) => {...current, _quietHoursKey: hours.toJson()},
    );
    return NotificationQuietHours.fromJson(saved[_quietHoursKey]);
  }

  /// Turns [type] on or off for the account and returns the types that are
  /// off afterwards. Every other setting, and every other type, is kept.
  static Future<Set<String>> setEnabled(NotificationType type, bool enabled) =>
      setGroupEnabled([type], enabled);

  /// Turns every type in [types] on or off together in one settings update and
  /// returns the types that are off afterwards. Every other setting and
  /// unknown type key is preserved.
  static Future<Set<String>> setGroupEnabled(
    Iterable<NotificationType> types,
    bool enabled,
  ) async {
    final wires = {for (final type in types) type.wire};
    final saved = await SettingsService.updateMySettings((current) {
      final disabled = _disabledIn(current);
      enabled ? disabled.removeAll(wires) : disabled.addAll(wires);
      return {...current, _disabledKey: disabled.toList()};
    });
    return _disabledIn(saved);
  }

  static Set<String> _disabledIn(Map<String, dynamic> settings) {
    final disabled = settings[_disabledKey];
    return disabled is List ? disabled.whereType<String>().toSet() : {};
  }
}
