import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/cast_state.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show CastTarget;

/// The cast API: `/api/v1/cast` (#4191). The Quark finds the TVs on its home
/// network and drives them itself; the app only says what to show and moves
/// it along.
///
/// A 4xx or 5xx carries the Quark's own sentence ("the TV did not answer"),
/// so it goes through [throwApiError].
class CastService with AuthenticatedService {
  CastService._();
  static final CastService instance = CastService._();

  static const _path = '$apiBasePath/cast';
  static const _json = {'Content-Type': 'application/json'};

  /// The TVs on the home network. Takes about three seconds.
  ///
  /// api: GET /api/v1/cast/targets
  static Future<List<CastTarget>> targets() async {
    final body = _read(
      await instance.authenticatedGet(apiBaseUri.resolve('$_path/targets')),
      'list the TVs',
    );
    return [
      for (final target
          in (body['targets'] as List? ?? const [])
              .cast<Map<String, dynamic>>())
        CastTarget(
          id: target['id'] as String? ?? '',
          name: target['name'] as String? ?? '',
        ),
    ];
  }

  /// What the account is casting, or null for nothing.
  ///
  /// api: GET /api/v1/cast
  static Future<CastState?> current() async {
    final body = _read(
      await instance.authenticatedGet(apiBaseUri.resolve(_path)),
      'load the cast',
    );
    final cast = body['cast'];
    return cast is Map<String, dynamic> ? CastState.fromJson(cast) : null;
  }

  /// Shows [photos] on the TV [targetId], in order, from [startIndex].
  ///
  /// api: POST /api/v1/cast
  static Future<CastState> start({
    required String targetId,
    required List<({String serial, String relPath})> photos,
    required int startIndex,
    required int intervalSeconds,
  }) async => CastState.fromJson(
    _read(
      await instance.authenticatedPost(
        apiBaseUri.resolve(_path),
        headers: _json,
        body: jsonEncode({
          'targetId': targetId,
          'photos': [
            for (final photo in photos)
              {'serial': photo.serial, 'relPath': photo.relPath},
          ],
          'startIndex': startIndex,
          'intervalSeconds': intervalSeconds,
        }),
      ),
      'start the cast',
    ),
  );

  /// Moves the cast: [action] is `next`, `previous`, `pause` or `resume`.
  ///
  /// api: POST /api/v1/cast/command
  static Future<CastState> command(String action) async => CastState.fromJson(
    _read(
      await instance.authenticatedPost(
        apiBaseUri.resolve('$_path/command'),
        headers: _json,
        body: jsonEncode({'action': action}),
      ),
      'move the cast',
    ),
  );

  /// Ends the cast, and the TV's access to the photos.
  ///
  /// api: DELETE /api/v1/cast
  static Future<void> stop() async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve(_path),
    );
    if (response.statusCode != 204) {
      throwApiError(
        response.statusCode,
        serverErrorText(response.body),
        'stop the cast',
      );
    }
  }

  static Map<String, dynamic> _read(http.Response response, String context) {
    if (response.statusCode != 200) {
      throwApiError(
        response.statusCode,
        serverErrorText(response.body),
        context,
      );
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }
}
