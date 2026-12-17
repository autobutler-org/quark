import 'package:material_ui/material_ui.dart';
import 'package:quark/services/slides_service.dart';
import 'package:quark/widgets/slides/import/power_point_import_summary_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Says what "Open as Quark slides" left out of the `.qslide` it wrote, and
/// offers to open it (#3268). Shown only when there are warnings; the dialog
/// pops with true for Open and false for Not now.
///
/// Keys: `presentation_imported_later` and `presentation_imported_open`.
class PresentationImportedDialog extends StatelessWidget {
  /// Creates the summary dialog for [result].
  const PresentationImportedDialog({required this.result, super.key});

  /// The completed import result.
  final PowerPointImport result;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final qslideName = result.path.split('/').last;
    final groups = PowerPointImportSummaryDialog.grouped(result.warnings);
    return AlertDialog(
      title: Text('Saved as "$qslideName"'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spacingSm,
          children: [
            const Text(
              'The original file is unchanged. Some parts could not be '
              'carried over:',
            ),
            for (final group in groups)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('• ${group.message}', style: theme.textTheme.bodyMedium),
                  Text(
                    PowerPointImportSummaryDialog.where(group.slides),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tokens.mutedForeground,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('presentation_imported_later'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Not now'),
        ),
        FilledButton(
          key: const ValueKey('presentation_imported_open'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Open'),
        ),
      ],
    );
  }
}
