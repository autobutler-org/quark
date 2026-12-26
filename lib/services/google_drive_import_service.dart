import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Server-reported Google Drive import capabilities and writable drives.
@immutable
class GoogleDriveImportConfig {
  /// Creates a configuration payload.
  const GoogleDriveImportConfig({
    required this.relayConfigured,
    required this.drives,
  });

  /// Whether operator relay OAuth env vars are configured on this Quark.
  final bool relayConfigured;

  /// Writable destination drives available to the signed-in account.
  final List<GoogleDriveDestinationDrive> drives;
}

/// Queued Google Drive import confirmation returned by `POST /api/v1/gdrive/imports`.
@immutable
class QueuedGoogleDriveImport {
  /// Creates a queued import reference.
  const QueuedGoogleDriveImport({
    required this.jobId,
    required this.deviceSerial,
    required this.relPath,
  });

  /// Background job ID on the Quark.
  final int jobId;

  /// Destination drive serial (`''` for internal drive).
  final String deviceSerial;

  /// Destination folder path created for this import.
  final String relPath;
}

/// Calls `/api/v1/gdrive/*` to configure, authorize, start, inspect, resume,
/// and cancel Google Drive library imports (#3985).
class GoogleDriveImportService with AuthenticatedService {
  GoogleDriveImportService._();

  /// The shared service instance.
  static final GoogleDriveImportService instance = GoogleDriveImportService._();

  /// Reads whether operator relay OAuth is configured and lists writable
  /// destination drives with available free space.
  ///
  /// api: GET /api/v1/gdrive/config
  static Future<GoogleDriveImportConfig> fetchConfig() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/gdrive/config'),
    );
    throwUnlessOk(
      response,
      'load Google Drive import configuration',
      clientErrorsOnly: true,
    );
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw Exception('Unexpected Google Drive config response');
    }
    final rawDrives = body['drives'];
    final drives = <GoogleDriveDestinationDrive>[];
    if (rawDrives is List) {
      for (final entry in rawDrives) {
        if (entry is! Map<String, dynamic>) continue;
        drives.add(
          GoogleDriveDestinationDrive(
            serial: entry['serial'] as String? ?? '',
            name: entry['name'] as String? ?? 'Drive',
            isInternal: entry['isInternal'] as bool? ?? false,
            freeBytes: (entry['freeBytes'] as num?)?.toInt() ?? 0,
          ),
        );
      }
    }
    return GoogleDriveImportConfig(
      relayConfigured: body['relayConfigured'] as bool? ?? false,
      drives: drives,
    );
  }

  /// Starts a PKCE OAuth authorization session on the Quark and returns the
  /// browser consent URL.
  ///
  /// api: POST /api/v1/gdrive/auth/start
  static Future<GoogleDriveAuthSession> startAuth({
    required String mode,
    String clientId = '',
    String clientSecret = '',
    String redirectUri = '',
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/gdrive/auth/start'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'mode': mode,
        'clientId': clientId,
        'clientSecret': clientSecret,
        'redirectUri': redirectUri,
      }),
    );
    throwUnlessOk(
      response,
      'start Google Drive authorization',
      clientErrorsOnly: true,
    );
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw Exception('Unexpected Google Drive auth response');
    }
    return GoogleDriveAuthSession(
      state: body['state'] as String? ?? '',
      authUrl: body['authUrl'] as String? ?? '',
      redirectUri: body['redirectUri'] as String? ?? '',
      mode: body['mode'] as String? ?? mode,
    );
  }

  /// Exchanges the authorization code (from pasted loopback redirect URL/code
  /// or operator relay) and queues the Google Drive import job.
  ///
  /// api: POST /api/v1/gdrive/imports
  static Future<QueuedGoogleDriveImport> startImport({
    required String deviceSerial,
    required String state,
    String codeOrRedirectUrl = '',
    bool useRelay = false,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/gdrive/imports'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': deviceSerial,
        'state': state,
        'codeOrRedirectUrl': codeOrRedirectUrl,
        'useRelay': useRelay,
      }),
    );
    throwUnlessOk(
      response,
      'start the Google Drive import',
      clientErrorsOnly: true,
    );
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw Exception('Unexpected Google Drive import start response');
    }
    return QueuedGoogleDriveImport(
      jobId: (body['jobId'] as num?)?.toInt() ?? 0,
      deviceSerial: body['deviceSerial'] as String? ?? '',
      relPath: body['relPath'] as String? ?? '',
    );
  }

  /// Lists the signed-in account's Google Drive import jobs, newest first.
  ///
  /// api: GET /api/v1/gdrive/imports
  static Future<List<GoogleDriveImportJob>> listImports() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/gdrive/imports'),
    );
    throwUnlessOk(
      response,
      'load Google Drive imports',
      clientErrorsOnly: true,
    );
    final body = jsonDecode(response.body);
    if (body is! List) {
      throw Exception('Unexpected Google Drive imports list response');
    }
    return [
      for (final item in body)
        if (item is Map<String, dynamic>) parseJob(item),
    ];
  }

  /// Resumes a paused or failed Google Drive import job using its existing
  /// destination folder, checkpoint, and stored refresh token.
  ///
  /// api: POST /api/v1/gdrive/imports/{id}/resume
  static Future<GoogleDriveImportJob> resumeImport(int jobId) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/gdrive/imports/$jobId/resume'),
    );
    throwUnlessOk(
      response,
      'resume the Google Drive import',
      clientErrorsOnly: true,
    );
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw Exception('Unexpected Google Drive resume response');
    }
    return parseJob(body);
  }

  /// Cancels a Google Drive import job, revokes the refresh token at Google,
  /// and deletes the stored token file from the Quark.
  ///
  /// api: POST /api/v1/gdrive/imports/{id}/cancel
  static Future<GoogleDriveImportJob> cancelImport(int jobId) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/gdrive/imports/$jobId/cancel'),
    );
    throwUnlessOk(
      response,
      'cancel the Google Drive import',
      clientErrorsOnly: true,
    );
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw Exception('Unexpected Google Drive cancel response');
    }
    return parseJob(body);
  }

  /// Parses one `ImportJobView` JSON object returned by the Quark into a
  /// [GoogleDriveImportJob].
  static GoogleDriveImportJob parseJob(Map<String, dynamic> json) {
    final detail = json['detail'] is Map<String, dynamic>
        ? json['detail'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return GoogleDriveImportJob(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? 'Google Drive import',
      status: json['status'] as String? ?? 'pending',
      progress: (json['progress'] as num?)?.toDouble() ?? 0.0,
      phase: _parsePhase(detail['phase'] as String?),
      destinationSerial: detail['destinationSerial'] as String? ?? '',
      destinationPath: detail['destinationPath'] as String? ?? '',
      reportPath: detail['reportPath'] as String? ?? '',
      totalFiles: (detail['totalFiles'] as num?)?.toInt() ?? 0,
      completedFiles: (detail['completedFiles'] as num?)?.toInt() ?? 0,
      exportedFiles: (detail['exportedFiles'] as num?)?.toInt() ?? 0,
      skippedFiles: (detail['skippedFiles'] as num?)?.toInt() ?? 0,
      failedFiles: (detail['failedFiles'] as num?)?.toInt() ?? 0,
      blobBytesTotal: (detail['blobBytesTotal'] as num?)?.toInt() ?? 0,
      bytesWritten: (detail['bytesWritten'] as num?)?.toInt() ?? 0,
      freeSpaceBytes: (detail['freeSpaceBytes'] as num?)?.toInt() ?? 0,
      requiredBytesEstimate:
          (detail['requiredBytesEstimate'] as num?)?.toInt() ?? 0,
      currentFile: detail['currentFile'] as String? ?? '',
      rateLimited: detail['rateLimited'] as bool? ?? false,
      message: detail['message'] as String? ?? '',
      hasToken: json['hasToken'] as bool? ?? false,
    );
  }

  static GoogleDriveImportPhase _parsePhase(String? raw) {
    switch (raw) {
      case 'listing':
        return GoogleDriveImportPhase.listing;
      case 'transferring':
        return GoogleDriveImportPhase.transferring;
      case 'completed':
        return GoogleDriveImportPhase.completed;
      case 'paused_disk_full':
        return GoogleDriveImportPhase.pausedDiskFull;
      case 'canceled':
        return GoogleDriveImportPhase.canceled;
      case 'failed':
        return GoogleDriveImportPhase.failed;
      default:
        return GoogleDriveImportPhase.listing;
    }
  }
}
