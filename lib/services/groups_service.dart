import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/group.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The group routes an admin uses, under `/api/v1/admin/groups` (#1910). The
/// Quark answers anyone else with 403.
///
/// A refusal the Quark explains in its own words, such as "a group with that
/// name already exists", goes through [throwApiError], which passes that text
/// on. Two answers get the app's copy instead: 403 reads as a permission
/// failure through [Errors], and adding an account the Quark won't take
/// becomes [Errors.cannotJoinGroup].
class GroupsService with AuthenticatedService {
  GroupsService._();
  static final GroupsService instance = GroupsService._();

  /// What the Quark says when the account being added is missing, waiting for
  /// approval, or turned off. It names a username, but the route takes an id,
  /// so the app words it itself.
  static const _accountCannotJoin = 'no account has that username';

  /// Every group, `everyone` first, each with its members.
  ///
  /// api: GET /api/v1/admin/groups
  static Future<List<Group>> list() async {
    final response = await instance.authenticatedGet(_groupsUri());
    _check(response, 'list groups');
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(Group.fromJson)
        .toList(growable: false);
  }

  /// Creates a group named [name], with no members.
  ///
  /// api: POST /api/v1/admin/groups
  static Future<void> create(String name) async {
    final response = await instance.authenticatedPost(
      _groupsUri(),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    _check(response, 'create group');
  }

  /// Renames the group [id] to [name]. The Quark's answer leaves the members
  /// out, so a caller lists the groups again rather than reading it.
  ///
  /// api: PUT /api/v1/admin/groups/{id}
  static Future<void> rename(int id, String name) async {
    final response = await instance.authenticatedPut(
      _groupsUri('/$id'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    _check(response, 'rename group $id');
  }

  /// Deletes the group [id]. Whatever was shared with it stops being shared
  /// with its members.
  ///
  /// api: DELETE /api/v1/admin/groups/{id}
  static Future<void> delete(int id) async {
    final response = await instance.authenticatedDelete(_groupsUri('/$id'));
    _check(response, 'delete group $id');
  }

  /// Adds the account [userId] to the group [groupId]. Adding a member twice
  /// changes nothing. Only an account that can sign in can be added.
  ///
  /// api: PUT /api/v1/admin/groups/{id}/members/{userId}
  static Future<void> addMember(int groupId, int userId) async {
    final response = await instance.authenticatedPut(
      _groupsUri('/$groupId/members/$userId'),
    );
    if (response.statusCode == 404 &&
        serverErrorText(response.body) == _accountCannotJoin) {
      throw const MessageException(Errors.cannotJoinGroup);
    }
    _check(response, 'add member $userId to group $groupId');
  }

  /// Takes the account [userId] out of the group [groupId].
  ///
  /// api: DELETE /api/v1/admin/groups/{id}/members/{userId}
  static Future<void> removeMember(int groupId, int userId) async {
    final response = await instance.authenticatedDelete(
      _groupsUri('/$groupId/members/$userId'),
    );
    _check(response, 'remove member $userId from group $groupId');
  }

  /// api: none
  static Uri _groupsUri([String suffix = '']) =>
      apiBaseUri.resolve('$apiBasePath/admin/groups$suffix');

  /// Throws for a refused [response].
  static void _check(http.Response response, String context) =>
      throwUnlessOk(response, context, genericForbidden: true);
}
