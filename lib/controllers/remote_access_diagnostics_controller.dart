import 'package:flutter/foundation.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_diagnostics.dart';
import 'package:quark/utils/remote_access_report.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Quark's remote access diagnostics on Quark admin › Network (#3613):
/// reads them, runs Test connection, and builds the report to copy.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class RemoteAccessDiagnosticsController extends ChangeNotifier
    with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  RemoteAccessDiagnosticsController({
    Future<RemoteAccessDiagnostics> Function({bool test}) getDiagnostics =
        RemoteAccessService.getDiagnostics,
    Future<String?> Function() quarkVersion = readQuarkVersion,
    DateTime Function() now = DateTime.now,
  }) : _getDiagnostics = getDiagnostics,
       _quarkVersion = quarkVersion,
       _now = now;

  final Future<RemoteAccessDiagnostics> Function({bool test}) _getDiagnostics;
  final Future<String?> Function() _quarkVersion;
  final DateTime Function() _now;

  RemoteAccessDiagnostics? _diagnostics;
  String? _version;
  bool _isLoading = false;
  bool _isTesting = false;
  String? _error;

  /// The last diagnostics read, or null before the first.
  RemoteAccessDiagnostics? get diagnostics => _diagnostics;

  /// [diagnostics] as the panel's lines, empty before the first read.
  List<RemoteAccessDiagnostic> get lines {
    final diagnostics = _diagnostics;
    return diagnostics == null ? const [] : quarkDiagnostics(diagnostics);
  }

  /// Whether a read is in flight.
  bool get isLoading => _isLoading;

  /// Whether Test connection is running.
  bool get isTesting => _isTesting;

  /// Why the last read failed, from [Errors], or null.
  String? get error => _error;

  /// Reads the diagnostics, and the Quark's version for the report.
  Future<void> load() => _read(test: false);

  /// Reads the diagnostics again and checks that the Quark answers on its
  /// remote address.
  Future<void> test() => _read(test: true);

  Future<void> _read({required bool test}) async {
    if (test) {
      _isTesting = true;
    } else {
      _isLoading = true;
    }
    _error = null;
    notifyListeners();
    try {
      final results = await Future.wait<Object?>([
        _getDiagnostics(test: test),
        _version == null ? _quarkVersion() : Future.value(_version),
      ]);
      _diagnostics = results[0]! as RemoteAccessDiagnostics;
      _version = results[1] as String?;
    } catch (error) {
      debugPrint('[remote_access_diagnostics_controller.dart] $error');
      _error = Errors.message(
        error,
        test ? 'test the connection' : 'load remote access details',
      );
    } finally {
      _isLoading = false;
      _isTesting = false;
      notifyListeners();
    }
  }

  /// The report to copy for support, or null before the first read.
  String? report({required String appVersion, required String platform}) {
    if (_diagnostics == null) return null;
    return buildRemoteAccessReport(
      subject: 'your Quark',
      diagnostics: lines,
      appVersion: appVersion,
      quarkVersion: _version,
      platform: platform,
      now: _now(),
    );
  }
}

/// The Quark's version for a report: its release, or "development build",
/// and the first seven characters of its commit. Null when it can't be read.
Future<String?> readQuarkVersion() async {
  try {
    final version = await FilesService.getInstalledVersion();
    final semver = version['semver'] as String? ?? '';
    final commit = version['gitCommit'] as String? ?? '';
    final release = semver.isEmpty || semver == 'NOSEMVER'
        ? 'development build'
        : semver;
    final short = commit.length > 7 ? commit.substring(0, 7) : commit;
    return short.isEmpty ? release : '$release ($short)';
  } catch (error) {
    debugPrint('[remote_access_diagnostics_controller.dart] version: $error');
    return null;
  }
}
