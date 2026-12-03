import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_detail_row.dart';
import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// What one phone has safely on the Quark and what it has not (#4166): when
/// its last backup finished, how many photos and videos are backed up and
/// left, the newest capture date the Quark holds, and how many wait on
/// iCloud.
///
/// [status] is a line about a run in progress or how the last one ended,
/// with a loader beside it while [isRunning]. [warning], when given, sits
/// above everything in a warning-tinted row, such as a phone that has not
/// backed up in a week. [isLoading] shows a loader in place of the counts.
/// The caller words [lastBackup], [status] and [warning].
///
/// Key prefixes: `phone_backup_summary` on the card, `phone_backup_warning`
/// on the warning, `phone_backup_status` on the status line, and
/// `phone_backup_summary_<field>` on each row, `<field>` one of
/// `last_backup`, `backed_up`, `remaining`, `newest_capture` and `icloud`.
///
/// ```dart
/// PhoneBackupSummary(
///   lastBackup: '2 hours ago',
///   backedUp: 3398,
///   remaining: 2,
///   newestCapture: DateTime(2026, 12, 1),
///   waitingOnICloud: 5,
///   warning: needsCatchUp ? catchUpWarning : null,
/// );
/// ```
class PhoneBackupSummary extends StatelessWidget {
  /// Creates the summary.
  const PhoneBackupSummary({
    required this.lastBackup,
    this.backedUp = 0,
    this.remaining = 0,
    this.newestCapture,
    this.waitingOnICloud = 0,
    this.status,
    this.isRunning = false,
    this.warning,
    this.isLoading = false,
    super.key,
  });

  /// When the last backup finished, already worded: "2 hours ago".
  final String lastBackup;

  /// Photos and videos the Quark holds.
  final int backedUp;

  /// Photos and videos it does not hold yet.
  final int remaining;

  /// The newest capture date among the backed-up photos, null when none
  /// is known. Hidden when null.
  final DateTime? newestCapture;

  /// Photos and videos whose original is only in iCloud. Hidden when zero.
  final int waitingOnICloud;

  /// A line about the run in progress or how the last one ended. Null hides
  /// it.
  final String? status;

  /// Whether a run is going, which puts a loader beside [status].
  final bool isRunning;

  /// A warning shown above the summary. Null hides it.
  final String? warning;

  /// Whether the summary is still loading.
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final localizations = MaterialLocalizations.of(context);
    final warning = this.warning;
    final status = this.status;
    final newestCapture = this.newestCapture;
    String count(int value) => localizations.formatDecimal(value);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingMd,
      children: [
        if (warning != null)
          Container(
            key: const ValueKey('phone_backup_warning'),
            padding: EdgeInsets.all(tokens.spacingMd),
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                tokens.warning.withValues(alpha: 0.08),
                tokens.card,
              ),
              borderRadius: BorderRadius.circular(tokens.radiusLg),
              border: Border.all(color: tokens.warning.withValues(alpha: 0.4)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacingSm,
              children: [
                Icon(QuarkIcons.warning_amber, size: 18, color: tokens.warning),
                Expanded(
                  child: Text(
                    warning,
                    style: TextStyle(color: tokens.foreground),
                  ),
                ),
              ],
            ),
          ),
        Container(
          key: const ValueKey('phone_backup_summary'),
          padding: EdgeInsets.all(tokens.spacingMd),
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: BorderRadius.circular(tokens.radiusLg),
            border: Border.all(color: tokens.border),
          ),
          child: Semantics(
            liveRegion: true,
            child: isLoading
                ? const Center(child: QuarkLoader(size: 20))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (status != null)
                        Padding(
                          key: const ValueKey('phone_backup_status'),
                          padding: EdgeInsets.only(bottom: tokens.spacingSm),
                          child: Row(
                            spacing: tokens.spacingSm,
                            children: [
                              if (isRunning) const QuarkLoader(size: 14),
                              Expanded(
                                child: Text(
                                  status,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: tokens.foreground,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      QuarkDetailRow(
                        key: const ValueKey('phone_backup_summary_last_backup'),
                        label: 'Last backup',
                        value: lastBackup,
                      ),
                      QuarkDetailRow(
                        key: const ValueKey('phone_backup_summary_backed_up'),
                        label: 'Photos and videos backed up',
                        value: count(backedUp),
                      ),
                      QuarkDetailRow(
                        key: const ValueKey('phone_backup_summary_remaining'),
                        label: 'Left to back up',
                        value: count(remaining),
                      ),
                      if (newestCapture != null)
                        QuarkDetailRow(
                          key: const ValueKey(
                            'phone_backup_summary_newest_capture',
                          ),
                          label: 'Newest photo on your Quark',
                          value:
                              '${localizations.formatMediumDate(newestCapture)}, '
                              '${localizations.formatYear(newestCapture)}',
                        ),
                      if (waitingOnICloud > 0)
                        QuarkDetailRow(
                          key: const ValueKey('phone_backup_summary_icloud'),
                          label: 'Waiting on iCloud',
                          value: count(waitingOnICloud),
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}
