import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/remote_access_diagnostic.dart';
import '../../theme/quark_tokens.dart';

/// One line of [RemoteAccessDiagnosticsPanel]: an icon for the line's tone,
/// its label, and its value beside it on a wide screen or under it on a
/// narrow one.
///
/// Key: `remote_access_diagnostic_<id>`.
class RemoteAccessDiagnosticRow extends StatelessWidget {
  /// Creates the row for [diagnostic].
  const RemoteAccessDiagnosticRow({required this.diagnostic, super.key});

  /// The line to show.
  final RemoteAccessDiagnostic diagnostic;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final (icon, color) = switch (diagnostic.tone) {
      RemoteAccessDiagnosticTone.good => (
        QuarkIcons.check_circle_outline,
        tokens.success,
      ),
      RemoteAccessDiagnosticTone.warning => (
        QuarkIcons.warning_amber,
        tokens.warning,
      ),
      RemoteAccessDiagnosticTone.problem => (
        QuarkIcons.error_outline,
        tokens.error,
      ),
      RemoteAccessDiagnosticTone.neutral => (
        QuarkIcons.info_outline,
        tokens.mutedForeground,
      ),
    };
    return Padding(
      key: ValueKey('remote_access_diagnostic_${diagnostic.id}'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Wrap(
              spacing: tokens.spacingSm,
              children: [
                Text(
                  diagnostic.label,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  diagnostic.value,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
