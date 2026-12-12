import 'dart:convert';

import 'package:quark/models/trip.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';

/// Calls the trips API (#4187): the trips the Quark finds in the signed-in
/// account's photos from their capture times and GPS positions, and the
/// home, names and hides the account keeps in its own settings.
///
/// Every failure is an [ApiException] carrying the Quark's status.
class TripsService with AuthenticatedService {
  TripsService._();
  static final TripsService instance = TripsService._();

  /// api: none
  static Uri _apiUri(String path) => apiBaseUri.resolve('/api/v0$path');

  /// Whether the account lets Photos use where its photos were taken, which
  /// is whether Photos has a Trips row.
  ///
  /// api: GET /api/v0/settings/photo-map
  static Future<bool> isEnabled() async {
    final response = await instance.authenticatedGet(
      _apiUri('/settings/photo-map'),
    );
    return _json(response.statusCode, response.body, 'photo map')['enabled'] ==
        true;
  }

  /// The account's trips and home.
  ///
  /// api: GET /api/v0/photos/trips
  static Future<TripsOverview> getTrips() async {
    final response = await instance.authenticatedGet(_apiUri('/photos/trips'));
    return TripsOverview.fromJson(
      _json(response.statusCode, response.body, 'trips'),
    );
  }

  /// One trip with its photos.
  ///
  /// api: GET /api/v0/photos/trips/{id}
  static Future<Trip> getTrip(String id) async {
    final response = await instance.authenticatedGet(
      _apiUri('/photos/trips/${Uri.encodeComponent(id)}'),
    );
    return Trip.fromJson(_json(response.statusCode, response.body, 'trip'));
  }

  /// Saves [home] as the account's home.
  ///
  /// api: none
  static Future<void> setHome(TripHome home) =>
      SettingsService.updateMySettings(
        (current) => {...current, 'tripHome': home.toJson()},
      );

  /// Saves the name and hidden flag of the trip [id]. An empty name that is
  /// not hidden drops the trip's entry, so the list stays short.
  ///
  /// api: none
  static Future<void> setOverride(
    String id, {
    required String name,
    required bool hidden,
  }) => SettingsService.updateMySettings((current) {
    final overrides = <String, dynamic>{
      ...?current['tripOverrides'] as Map<String, dynamic>?,
    };
    if (name.isEmpty && !hidden) {
      overrides.remove(id);
    } else {
      overrides[id] = {if (name.isNotEmpty) 'name': name, 'hidden': hidden};
    }
    return {...current, 'tripOverrides': overrides};
  });

  static Map<String, dynamic> _json(int status, String body, String what) {
    if (status < 200 || status >= 300) {
      throw ApiException(status, 'Failed to fetch $what');
    }
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : const {};
  }
}
