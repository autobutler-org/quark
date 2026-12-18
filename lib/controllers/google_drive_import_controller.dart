import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/services/google_drive_import_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Coordinates state, OAuth flow, job polling, resume, and cancellation for
/// [GoogleDriveImportPage] (#3985).
///
/// Service calls are injectable so controller tests pass fakes without a
/// mocking library.
class GoogleDriveImportController extends ChangeNotifier {
  /// Creates a controller backed by [GoogleDriveImportService] by default.
  GoogleDriveImportController({
    Future<GoogleDriveImportConfig> Function()? fetchConfig,
    Future<List<GoogleDriveImportJob>> Function()? listImports,
    Future<GoogleDriveAuthSession> Function({
      required String mode,
      String clientId,
      String clientSecret,
      String redirectUri,
    })?
    startAuth,
    Future<QueuedGoogleDriveImport> Function({
      required String deviceSerial,
      required String state,
      String codeOrRedirectUrl,
      bool useRelay,
    })?
    startImport,
    Future<GoogleDriveImportJob> Function(int jobId)? resumeImport,
    Future<GoogleDriveImportJob> Function(int jobId)? cancelImport,
    Duration pollInterval = const Duration(seconds: 2),
  }) : _fetchConfig = fetchConfig ?? GoogleDriveImportService.fetchConfig,
       _listImports = listImports ?? GoogleDriveImportService.listImports,
       _startAuth = startAuth ?? GoogleDriveImportService.startAuth,
       _startImport = startImport ?? GoogleDriveImportService.startImport,
       _resumeImport = resumeImport ?? GoogleDriveImportService.resumeImport,
       _cancelImport = cancelImport ?? GoogleDriveImportService.cancelImport,
       _pollInterval = pollInterval;

  final Future<GoogleDriveImportConfig> Function() _fetchConfig;
  final Future<List<GoogleDriveImportJob>> Function() _listImports;
  final Future<GoogleDriveAuthSession> Function({
    required String mode,
    String clientId,
    String clientSecret,
    String redirectUri,
  })
  _startAuth;
  final Future<QueuedGoogleDriveImport> Function({
    required String deviceSerial,
    required String state,
    String codeOrRedirectUrl,
    bool useRelay,
  })
  _startImport;
  final Future<GoogleDriveImportJob> Function(int jobId) _resumeImport;
  final Future<GoogleDriveImportJob> Function(int jobId) _cancelImport;
  final Duration _pollInterval;

  bool _disposed = false;
  bool _isLoading = true;
  bool _isSubmitting = false;
  bool _relayConfigured = false;
  String? _error;
  List<GoogleDriveDestinationDrive> _drives = const [];
  String _selectedDriveSerial = '';
  GoogleDriveAuthSession? _authSession;
  List<GoogleDriveImportJob> _jobs = const [];
  Timer? _pollTimer;

  /// Whether the initial configuration and job fetch is in flight.
  bool get isLoading => _isLoading;

  /// Whether a user-initiated OAuth or job action is in flight.
  bool get isSubmitting => _isSubmitting;

  /// Whether operator relay OAuth is configured on the Quark.
  bool get relayConfigured => _relayConfigured;

  /// Latest user-facing error built by [Errors.message], or null.
  String? get error => _error;

  /// Available writable destination drives on the Quark.
  List<GoogleDriveDestinationDrive> get drives => _drives;

  /// Currently selected destination drive serial (`''` for internal drive).
  String get selectedDriveSerial => _selectedDriveSerial;

  /// Active PKCE OAuth session awaiting consent completion, or null.
  GoogleDriveAuthSession? get authSession => _authSession;

  /// Current and past Google Drive import jobs, newest first.
  List<GoogleDriveImportJob> get jobs => _jobs;

  /// Reloads destination drives, relay configuration, and import job state.
  Future<void> refresh() async {
    try {
      final results = await Future.wait([_fetchConfig(), _listImports()]);
      if (_disposed) return;
      final config = results[0] as GoogleDriveImportConfig;
      final jobs = results[1] as List<GoogleDriveImportJob>;
      _relayConfigured = config.relayConfigured;
      _drives = config.drives;
      if (_drives.isNotEmpty &&
          !_drives.any((d) => d.serial == _selectedDriveSerial)) {
        _selectedDriveSerial = _drives.first.serial;
      }
      _jobs = jobs;
      _error = null;
      _syncPolling();
    } catch (e) {
      if (_disposed) return;
      _error = Errors.message(e, 'load Google Drive import status');
    } finally {
      if (!_disposed) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Selects the destination drive by [serial].
  void selectDrive(String serial) {
    if (_selectedDriveSerial == serial) return;
    _selectedDriveSerial = serial;
    notifyListeners();
  }

  /// Begins operator relay OAuth sign-in.
  Future<GoogleDriveAuthSession?> startRelayAuth() => _runAuth(mode: 'relay');

  /// Begins Desktop client OAuth sign-in with [clientId] and [clientSecret].
  Future<GoogleDriveAuthSession?> startDesktopAuth(
    String clientId,
    String clientSecret,
  ) =>
      _runAuth(mode: 'desktop', clientId: clientId, clientSecret: clientSecret);

  Future<GoogleDriveAuthSession?> _runAuth({
    required String mode,
    String clientId = '',
    String clientSecret = '',
  }) async {
    _setSubmitting(true);
    try {
      final session = await _startAuth(
        mode: mode,
        clientId: clientId,
        clientSecret: clientSecret,
      );
      if (_disposed) return null;
      _authSession = session;
      _error = null;
      return session;
    } catch (e) {
      if (_disposed) return null;
      _error = Errors.message(e, 'start Google Drive authorization');
      return null;
    } finally {
      _setSubmitting(false);
    }
  }

  /// Completes a relay OAuth session and starts the import job.
  Future<bool> completeRelayImport() => _completeImport(useRelay: true);

  /// Completes a Desktop OAuth session with [codeOrRedirectUrl] and starts the
  /// import job.
  Future<bool> completeDesktopImport(String codeOrRedirectUrl) =>
      _completeImport(codeOrRedirectUrl: codeOrRedirectUrl, useRelay: false);

  Future<bool> _completeImport({
    String codeOrRedirectUrl = '',
    required bool useRelay,
  }) async {
    final session = _authSession;
    if (session == null) return false;
    _setSubmitting(true);
    try {
      await _startImport(
        deviceSerial: _selectedDriveSerial,
        state: session.state,
        codeOrRedirectUrl: codeOrRedirectUrl,
        useRelay: useRelay,
      );
      if (_disposed) return false;
      _authSession = null;
      _error = null;
      _jobs = await _listImports();
      if (_disposed) return false;
      _syncPolling();
      return true;
    } catch (e) {
      if (_disposed) return false;
      _error = Errors.message(e, 'start the Google Drive import');
      return false;
    } finally {
      _setSubmitting(false);
    }
  }

  /// Discards the pending authorization session so the user can start over.
  void resetAuth() {
    _authSession = null;
    _error = null;
    notifyListeners();
  }

  /// Resumes a paused or failed import job by [jobId].
  Future<void> resumeJob(int jobId) async {
    _setSubmitting(true);
    try {
      await _resumeImport(jobId);
      if (_disposed) return;
      _error = null;
      _jobs = await _listImports();
      if (_disposed) return;
      _syncPolling();
    } catch (e) {
      if (_disposed) return;
      _error = Errors.message(e, 'resume the Google Drive import');
    } finally {
      _setSubmitting(false);
    }
  }

  /// Cancels an import job by [jobId] and revokes its Google credential.
  Future<void> cancelJob(int jobId) async {
    _setSubmitting(true);
    try {
      await _cancelImport(jobId);
      if (_disposed) return;
      _error = null;
      _jobs = await _listImports();
      if (_disposed) return;
      _syncPolling();
    } catch (e) {
      if (_disposed) return;
      _error = Errors.message(e, 'cancel the Google Drive import');
    } finally {
      _setSubmitting(false);
    }
  }

  void _setSubmitting(bool value) {
    if (_disposed) return;
    _isSubmitting = value;
    notifyListeners();
  }

  void _syncPolling() {
    final hasActive = _jobs.any((j) => j.isActive);
    if (hasActive && _pollTimer == null) {
      _pollTimer = Timer.periodic(_pollInterval, (_) => _pollJobs());
    } else if (!hasActive && _pollTimer != null) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  Future<void> _pollJobs() async {
    try {
      final latest = await _listImports();
      if (_disposed) return;
      _jobs = latest;
      _syncPolling();
      notifyListeners();
    } catch (_) {
      // Transient poll errors are ignored; manual refresh surfaces connectivity.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    super.dispose();
  }
}
