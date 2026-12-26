import 'dart:convert';

import 'package:quark/models/job.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The long-running job API: `/api/v1/jobs`.
///
/// A refusal throws [ApiException] rather than going through [throwApiError]:
/// a job's error text is a diagnostic, not copy for a user, so the status code
/// is what [Errors] reads. A retry's 422 is a [VideoRefusal], whose reason
/// code [Errors] reads too.
class JobsService with AuthenticatedService {
  JobsService._();
  static final JobsService instance = JobsService._();

  /// The jobs of the given [kinds] (see `JobKinds`), newest first. [kinds]
  /// must not be empty: the Quark rejects a listing that names no kind.
  ///
  /// api: GET /api/v1/jobs
  static Future<List<Job>> listJobs({required List<String> kinds}) async {
    final uri = listJobsUri(apiBaseUri, kinds);
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to list jobs');
    }
    final data = jsonDecode(response.body) as List? ?? const [];
    return data.whereType<Map<String, dynamic>>().map(Job.fromJson).toList();
  }

  /// `GET /api/v1/jobs` on [base], with one repeated `kind` parameter per
  /// entry in [kinds]: `?kind=a&kind=b`. Throws [ArgumentError] when [kinds] is
  /// empty, which the Quark would answer with a 400.
  ///
  /// api: none
  static Uri listJobsUri(Uri base, List<String> kinds) {
    if (kinds.isEmpty) {
      throw ArgumentError.value(kinds, 'kinds', 'must name at least one kind');
    }
    return base
        .resolve('$apiBasePath/jobs')
        .replace(queryParameters: {'kind': kinds});
  }

  /// Puts failed job [id] back to pending. The job keeps its id, so there is
  /// nothing to return. A 409 means it didn't fail, a 422 that its files are
  /// gone or, as a [VideoRefusal] naming the reason, that its video no longer
  /// reads as one (#4255), and a 404 that the Quark doesn't know it. Show a
  /// failure with `Errors.retryJob`.
  ///
  /// api: POST /api/v1/jobs/{id}/retry
  static Future<void> retryJob(int id) async {
    final uri = apiBaseUri.resolve('$apiBasePath/jobs/$id/retry');
    final response = await instance.authenticatedPost(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwVideoApiError(
        response.statusCode,
        response.body,
        'Failed to retry job',
      );
    }
  }

  /// Cancels job [id] and returns it as it now stands. A 409 means it had
  /// already finished.
  ///
  /// api: DELETE /api/v1/jobs/{id}
  static Future<Job> cancelJob(int id) async {
    final uri = apiBaseUri.resolve('$apiBasePath/jobs/$id');
    final response = await instance.authenticatedDelete(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to cancel job');
    }
    return Job.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }
}
