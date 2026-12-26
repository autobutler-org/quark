import 'dart:convert';

import 'package:quark/models/doctor_report.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Calls `/api/v1/doctor` for the host capability report shown in the Health
/// tab's Features section.
class DoctorService with AuthenticatedService {
  static final DoctorService _instance = DoctorService._();
  DoctorService._();

  /// Shared singleton instance.
  static DoctorService get instance => _instance;

  /// Fetches the Quark's capability report, returning `null` when an older
  /// backend answers 404 so callers hide the Features section cleanly.
  ///
  /// Pass [refresh] as `true` to force the backend to re-probe rather than
  /// serving its cached report.
  ///
  /// api: GET /api/v1/doctor
  static Future<DoctorReport?> getDoctor({bool refresh = false}) async {
    final path = refresh
        ? '$apiBasePath/doctor?refresh=true'
        : '$apiBasePath/doctor';
    final uri = apiBaseUri.resolve(path);
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode == 404) {
      return null;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to fetch capabilities');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid doctor response format');
    }
    final data = decoded['data'];
    if (data is Map<String, dynamic>) {
      return DoctorReport.fromJson(data);
    }
    return DoctorReport.fromJson(decoded);
  }
}
