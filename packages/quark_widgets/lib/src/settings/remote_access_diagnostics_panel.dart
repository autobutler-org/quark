import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/remote_access_diagnostic.dart';
import '../theme/quark_tokens.dart';
import 'remote_access_diagnostics_panel/remote_access_diagnostic_row.dart';

/// Remote access in detail, for an admin, a tester or support (#3613): one
/// line per fact, a Test connection button and a Copy report button. The
/// Quark's view and each phone's view use it with their own lines.
///
/// The panel only shows what it is given. The caller decides the lines and
/// their words, runs the test, and builds and copies the report.
///
/// Key prefixes: `remote_access_diagnostics` on the panel,
/// `remote_access_diagnostic_<id>` on each line,
/// `remote_access_diagnostics_test` and `remote_access_diagnostics_copy` on
/// the buttons, each rendered only when its callback is supplied, and
/// `remote_access_diagnostics_error` on the error line.
///
/// ```dart
/// RemoteAccessDiagnosticsPanel(
///   diagnostics: const [
///     RemoteAccessDiagnostic(
///       id: 'connected',
///       label: 'Connected',
///       value: 'Yes',
///       tone: RemoteAccessDiagnosticTone.good,
///     ),
///   ],
///   onTestConnection: controller.test,
///   onCopyReport: copyReport,
/// );
/// ```
class RemoteAccessDiagnosticsPanel extends StatelessWidget {
  /// Creates the panel showing [diagnostics].
  const RemoteAccessDiagnosticsPanel({
    required this.diagnostics,
    this.isLoading = false,
    this.isTesting = false,
    this.error,
    this.onTestConnection,
    this.onCopyReport,
    this.copyUnavailableReason,
    super.key,
  });

  /// The lines to show, in order.
  final List<RemoteAccessDiagnostic> diagnostics;

  /// Whether the lines are being read for the first time. With no lines yet
  /// the panel shows a loader in their place.
  final bool isLoading;

  /// Whether a connection test is running, which disables the test button
  /// and shows a loader on it.
  final bool isTesting;

  /// Why the lines could not be read, already in words for the user, or
  /// null.
  final String? error;

  /// Runs a connection test. Null hides the button.
  final VoidCallback? onTestConnection;

  /// Copies the report. Null hides the button.
  final VoidCallback? onCopyReport;

  /// Why copying is impossible right now, which disables the copy button and
  /// becomes its tooltip.
  final String? copyUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final copyReason = copyUnavailableReason;
    return Column(
      key: const ValueKey('remote_access_diagnostics'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isLoading && diagnostics.isEmpty)
          const Center(child: QuarkLoader(size: 20)),
        for (final diagnostic in diagnostics)
          RemoteAccessDiagnosticRow(diagnostic: diagnostic),
        if (error != null) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            error,
            key: const ValueKey('remote_access_diagnostics_error'),
            style: TextStyle(color: tokens.error),
          ),
        ],
        if (onTestConnection != null || onCopyReport != null) ...[
          SizedBox(height: tokens.spacingSm),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              if (onTestConnection case final onTest?)
                FilledButton.tonalIcon(
                  key: const ValueKey('remote_access_diagnostics_test'),
                  onPressed: isTesting ? null : onTest,
                  icon: isTesting
                      ? const QuarkLoader(size: 16)
                      : const Icon(QuarkIcons.refresh, size: 18),
                  label: Text(isTesting ? 'Testing…' : 'Test connection'),
                ),
              if (onCopyReport case final onCopy?)
                Tooltip(
                  message: copyReason ?? 'Copy a report to send to support',
                  child: OutlinedButton.icon(
                    key: const ValueKey('remote_access_diagnostics_copy'),
                    onPressed: copyReason == null ? onCopy : null,
                    icon: const Icon(QuarkIcons.content_copy, size: 18),
                    label: const Text('Copy report'),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
