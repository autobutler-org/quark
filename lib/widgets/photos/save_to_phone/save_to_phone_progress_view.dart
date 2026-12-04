import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Save to phone dialog while the run is going (#4167): finding the
/// files first, then how many of them have been tried, saved, and found
/// already on the phone.
///
/// Key prefixes: `save_to_phone_progress` on the progress row.
class SaveToPhoneProgressView extends StatelessWidget {
  /// Creates the view.
  const SaveToPhoneProgressView({
    required this.isPreparing,
    required this.isCanceling,
    required this.done,
    required this.total,
    required this.saved,
    required this.skipped,
    required this.progress,
    super.key,
  });

  /// Whether the run is still asking for permission and finding the files.
  final bool isPreparing;

  /// Whether Cancel was pressed and the files being saved are finishing.
  final bool isCanceling;

  /// How many files have been tried.
  final int done;

  /// How many files there are.
  final int total;

  /// How many files are saved.
  final int saved;

  /// How many files the phone already had.
  final int skipped;

  /// How far along, from 0 to 1.
  final double progress;

  @override
  Widget build(BuildContext context) {
    if (isPreparing) {
      return const Row(
        children: [
          QuarkLoader(size: 20),
          SizedBox(width: 12),
          Expanded(child: Text('Finding the photos…')),
        ],
      );
    }
    return QuarkProgressRow(
      key: const ValueKey('save_to_phone_progress'),
      title: isCanceling
          ? 'Stopping after the photos being saved…'
          : '$done of $total',
      status: '$saved saved · $skipped already on this phone',
      progress: progress,
    );
  }
}
