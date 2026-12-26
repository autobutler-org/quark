import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The computer backup status API, `/api/v1/computer-backups` (#5579): what
/// each of the account's computers last said about its folder backup.
class ComputerBackupService with AuthenticatedService {
  ComputerBackupService._();

  /// The shared service.
  static final ComputerBackupService instance = ComputerBackupService._();

  /// Where the computer [id] lives.
  ///
  /// api: none
  static Uri _computer(String id) => apiBaseUri.resolve(
    '$apiBasePath/computer-backups/${Uri.encodeComponent(id)}',
  );

  /// The account's own computers, the first to report first.
  ///
  /// api: GET /api/v1/computer-backups
  static Future<List<ComputerBackup>> list() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/computer-backups'),
    );
    _check(response, 'list computer backups');
    if (jsonDecode(response.body) case {'computers': final List computers}) {
      return [
        for (final computer in computers)
          ComputerBackup.fromJson(computer as Map<String, dynamic>),
      ];
    }
    throw const FormatException('Invalid computer backups');
  }

  /// Tells the Quark how the folder backup of the computer [id] is doing,
  /// replacing what it said before. The first report adds the computer to the
  /// account's list. [id] is 8 to 64 letters, digits, hyphens or underscores,
  /// made up once and kept on the computer.
  ///
  /// api: PUT /api/v1/computer-backups/{id}
  static Future<void> report(String id, ComputerBackupReport report) async {
    final response = await instance.authenticatedPut(
      _computer(id),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(report.toJson()),
    );
    _check(response, 'report the computer backup');
  }

  /// Removes the computer [id] and its status from the account's list. The
  /// files it backed up stay on the Quark.
  ///
  /// api: DELETE /api/v1/computer-backups/{id}
  static Future<void> remove(String id) async {
    final response = await instance.authenticatedDelete(_computer(id));
    _check(response, 'remove the computer');
  }

  static void _check(http.Response response, String context) {
    final status = response.statusCode;
    if (status < 200 || status >= 300) throw ApiException(status, context);
  }
}
