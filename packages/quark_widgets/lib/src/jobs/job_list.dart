import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/job_item.dart';
import '../models/upload_item.dart';
import '../theme/quark_tokens.dart';
import 'job_list/job_row.dart';
import 'job_list/upload_row.dart';

/// Long-running work: file [uploads] first, each with how much has arrived,
/// its rate and time left, then jobs, newest first, each with its status,
/// progress, and the Cancel or Retry action its [JobItem] offers.
///
/// Loading and error are inputs. A spinner or the [error] text replaces the
/// list only while there are no [items] and no [uploads]; with rows on screen
/// the error sits above them, so a failed refresh never hides what was
/// already known.
///
/// Key prefixes: `upload_row_<id>` and `upload_cancel_<id>` on each upload,
/// `job_row_<id>` on each job, `job_cancel_<id>` and `job_retry_<id>` on its
/// actions.
///
/// ```dart
/// JobList(
///   uploads: uploads.items,
///   items: controller.items,
///   isLoading: controller.isLoading,
///   error: controller.error,
///   onCancelUpload: cancelUpload,
///   onCancel: cancel,
///   onRetry: retry,
/// );
/// ```
class JobList extends StatelessWidget {
  /// Creates a list of [items].
  const JobList({
    required this.items,
    this.uploads = const [],
    this.isLoading = false,
    this.error,
    this.onCancel,
    this.onRetry,
    this.onCancelUpload,
    super.key,
  });

  /// The jobs to show, in order.
  final List<JobItem> items;

  /// The uploads to show above the jobs, in order.
  final List<UploadItem> uploads;

  /// Whether jobs are being fetched. Shows a spinner while [items] is empty.
  final bool isLoading;

  /// A sentence the caller composed about a failed fetch, or null.
  final String? error;

  /// Called with the id of the job whose Cancel was tapped.
  final ValueChanged<int>? onCancel;

  /// Called with the id of the job whose Retry was tapped.
  final ValueChanged<int>? onRetry;

  /// Called with the id of the upload whose Cancel was tapped.
  final ValueChanged<String>? onCancelUpload;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final errorText = error == null
        ? null
        : Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(
              error!,
              textAlign: TextAlign.center,
              style: TextStyle(color: tokens.error),
            ),
          );

    if (items.isEmpty && uploads.isEmpty) {
      if (isLoading) return const Center(child: QuarkLoader());
      if (errorText != null) return Center(child: errorText);
      return const EmptyStateWidget(
        icon: QuarkIcons.pending_actions_outlined,
        headline: 'No jobs yet',
        // Names the thing a household would recognize rather than the
        // category it belongs to: "conversions" is a word for someone who
        // already knows this page exists (#2038).
        subtext:
            'Work that takes a while — a big upload or converting a video, '
            'say — shows up here while your Quark gets on with it.',
      );
    }

    final rows = <Widget>[
      for (final upload in uploads)
        UploadRow(item: upload, onCancel: onCancelUpload),
      for (final item in items)
        JobRow(item: item, onCancel: onCancel, onRetry: onRetry),
    ];

    return ListView(
      children: [
        ?errorText,
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          rows[i],
        ],
      ],
    );
  }
}
