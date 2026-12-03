import 'package:material_ui/material_ui.dart';
import 'package:quark/models/save_to_phone.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// How a Save to phone run ended (#4167): how many files were saved and how
/// many the phone already had, then each file that failed with why. A run
/// that could not start shows only [error].
///
/// Key prefixes: `save_to_phone_summary` on the summary,
/// `save_to_phone_error` on [error], and `save_to_phone_failure_<index>` on
/// each failed file.
class SaveToPhoneResultView extends StatelessWidget {
  /// Creates the view.
  const SaveToPhoneResultView({
    required this.phase,
    required this.saved,
    required this.skipped,
    required this.failures,
    this.error,
    super.key,
  });

  /// How the run ended.
  final SaveToPhonePhase phase;

  /// How many files were saved.
  final int saved;

  /// How many files the phone already had.
  final int skipped;

  /// The files that failed, with why.
  final List<SaveToPhoneFailure> failures;

  /// Why nothing could be saved, from `Errors`, or null.
  final String? error;

  /// "1 photo" or "3 photos".
  static String photos(int count) => count == 1 ? '1 photo' : '$count photos';

  /// The summary's sentence.
  String get summary {
    final lead = phase == SaveToPhonePhase.canceled
        ? 'Canceled. Saved ${photos(saved)} to this phone before stopping.'
        : 'Saved ${photos(saved)} to this phone.';
    if (skipped == 0) return lead;
    return '$lead ${photos(skipped)} ${skipped == 1 ? 'was' : 'were'} '
        'already on it.';
  }

  @override
  Widget build(BuildContext context) {
    final error = this.error;
    if (error != null) {
      return Text(error, key: const ValueKey('save_to_phone_error'));
    }
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(summary, key: const ValueKey('save_to_phone_summary')),
        if (failures.isNotEmpty) ...[
          SizedBox(height: tokens.spacingMd),
          Text(
            "${photos(failures.length)} couldn't be saved:",
            style: textTheme.titleSmall,
          ),
          SizedBox(height: tokens.spacingXs),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: failures.length,
              itemBuilder: (context, index) => ListTile(
                key: ValueKey('save_to_phone_failure_$index'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(failures[index].name),
                subtitle: Text(failures[index].reason),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
