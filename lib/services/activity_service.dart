import 'dart:convert';

import 'package:quark/models/activity_event.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The audit log (#5448): what was done to the signed-in account, under
/// `/api/v1/account/activity`, and every account's events for an admin,
/// under `/api/v1/admin/activity`. The Quark answers anyone else asking for
/// the second with 403, which reads as a permission failure through
/// [Errors]. Nothing here changes the log: it can only be read.
class ActivityService with AuthenticatedService {
  ActivityService._();
  static final ActivityService instance = ActivityService._();

  static const _accountPath = '$apiBasePath/account/activity';
  static const _householdPath = '$apiBasePath/admin/activity';

  /// A page of what was done to the signed-in account, newest first.
  /// [before] is the page before's [ActivityPage.nextBefore].
  ///
  /// api: GET /api/v1/account/activity
  static Future<ActivityPage> listAccount({int? before}) =>
      _list(_accountPath, before, 'list account activity');

  /// A page of every account's events, newest first, for an admin. [before]
  /// is the page before's [ActivityPage.nextBefore].
  ///
  /// api: GET /api/v1/admin/activity
  static Future<ActivityPage> listHousehold({int? before}) =>
      _list(_householdPath, before, 'list household activity');

  /// Tells the Quark the account has looked at its activity up to event
  /// [eventId], which clears the bell's notice for it.
  ///
  /// api: PUT /api/v1/account/activity/seen
  static Future<void> markAccountSeen(int eventId) =>
      _markSeen(_accountPath, eventId, 'mark account activity seen');

  /// Tells the Quark this admin has looked at the activity log up to event
  /// [eventId], which clears the bell's notice for it.
  ///
  /// api: PUT /api/v1/admin/activity/seen
  static Future<void> markHouseholdSeen(int eventId) =>
      _markSeen(_householdPath, eventId, 'mark household activity seen');

  /// Fetches a page of the log at [path]. [context] names the call in the
  /// logs.
  ///
  /// api: none
  static Future<ActivityPage> _list(
    String path,
    int? before,
    String context,
  ) async {
    final response = await instance.authenticatedGet(
      apiBaseUri
          .resolve(path)
          .replace(
            queryParameters: before == null ? null : {'before': '$before'},
          ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, context);
    }
    final body = jsonDecode(response.body);
    return ActivityPage.fromJson(
      body is Map<String, dynamic> ? body : const {},
    );
  }

  /// Marks the log at [path] seen up to [eventId]. [context] names the call
  /// in the logs.
  ///
  /// api: none
  static Future<void> _markSeen(
    String path,
    int eventId,
    String context,
  ) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$path/seen'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'eventId': eventId}),
    );
    if (response.statusCode != 204) {
      throw ApiException(response.statusCode, context);
    }
  }
}
