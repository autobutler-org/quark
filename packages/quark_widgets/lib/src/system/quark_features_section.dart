import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../layout/quark_section.dart';
import '../models/feature_status_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_features_section/feature_fix_card.dart';
import 'quark_features_section/feature_problem_tile.dart';
import 'quark_features_section/feature_working_expander.dart';

/// Summarizes what this Quark can do with the software currently installed on
/// the host, surfacing problems first, deduplicating fix instructions by check
/// ID, and collapsing working features behind an expander.
///
/// All strings come from the supplied [features] and [checks] so unknown
/// feature or check IDs render generically with no client-side lookup.
///
/// Key prefixes: `features_recheck_button` on the Re-check button,
/// `features_summary` on the status summary line, `features_last_checked` on
/// the timestamp label, `feature_problem_<id>` on each problem row,
/// `feature_fix_<checkId>` and `feature_fix_copy_<checkId>` on each fix card
/// and its copy button, `features_working_toggle` on the working expander, and
/// `feature_working_<id>` on each expanded working row.
///
/// ```dart
/// QuarkFeaturesSection(
///   features: features,
///   checks: checks,
///   checkedAt: report.checkedAt,
///   isRechecking: isRechecking,
///   onRecheck: recheck,
///   onCopyCommand: (cmd) => copyToClipboard(context, cmd),
///   workingExpanded: workingExpanded,
///   onToggleWorking: toggleWorking,
/// );
/// ```
class QuarkFeaturesSection extends StatelessWidget {
  /// Creates a Features section from [features] and their backing [checks].
  const QuarkFeaturesSection({
    required this.features,
    required this.checks,
    this.checkedAt,
    this.now,
    this.isRechecking = false,
    this.onRecheck,
    this.onCopyCommand,
    this.clipboardUnavailableReason,
    this.workingExpanded = false,
    this.onToggleWorking,
    super.key,
  });

  /// User-facing capabilities reported by the Quark.
  final List<FeatureCapabilityItem> features;

  /// Diagnostic checks referenced by [features].
  final List<FeatureCheckItem> checks;

  /// When the Quark last probed its host capabilities. Null hides the label.
  final DateTime? checkedAt;

  /// Reference clock for formatting [checkedAt]. Defaults to `DateTime.now()`.
  final DateTime? now;

  /// Whether a manual re-check is currently in flight.
  final bool isRechecking;

  /// Called when the user taps **Re-check**. Null hides the button.
  final VoidCallback? onRecheck;

  /// Called when the user taps the copy button on a fix command.
  final Future<void> Function(String command)? onCopyCommand;

  /// Why copying is unavailable, forwarded to the fix card's copy button.
  final String? clipboardUnavailableReason;

  /// Whether the working features list is expanded.
  final bool workingExpanded;

  /// Called when the user taps the working features expander.
  final VoidCallback? onToggleWorking;

  String _formatLastChecked(DateTime timestamp) {
    final reference = (now ?? DateTime.now()).toUtc();
    final diff = reference.difference(timestamp.toUtc());
    if (diff.inSeconds < 60) {
      return 'Last checked just now';
    }
    if (diff.inMinutes < 60) {
      final mins = diff.inMinutes;
      return 'Last checked ${mins}m ago';
    }
    if (diff.inHours < 24) {
      final hrs = diff.inHours;
      return 'Last checked ${hrs}h ago';
    }
    final local = timestamp.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    return 'Last checked ${local.year}-$month-$day';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    final problems = <FeatureCapabilityItem>[];
    final working = <FeatureCapabilityItem>[];
    for (final feature in features) {
      if (feature.status == FeatureHealthStatus.ok) {
        working.add(feature);
      } else {
        problems.add(feature);
      }
    }

    // Deduplicate fixes by check ID while tracking every affected feature name
    // so one install command shows once and lists everything it unlocks.
    final checksById = <String, FeatureCheckItem>{
      for (final ch in checks) ch.id: ch,
    };
    final unlockedByCheckId = <String, List<String>>{};
    final orderedFixCheckIds = <String>[];

    for (final feature in problems) {
      for (final checkId in feature.checkIds) {
        final check = checksById[checkId];
        if (check == null ||
            check.status == FeatureHealthStatus.ok ||
            check.fix == null) {
          continue;
        }
        final list = unlockedByCheckId.putIfAbsent(checkId, () {
          orderedFixCheckIds.add(checkId);
          return <String>[];
        });
        if (!list.contains(feature.name)) {
          list.add(feature.name);
        }
      }
    }
    // Also surface any failing check with a fix even if no feature referenced
    // its ID (forward compatibility with newer backend reports).
    for (final check in checks) {
      if (check.status == FeatureHealthStatus.ok || check.fix == null) {
        continue;
      }
      if (!unlockedByCheckId.containsKey(check.id)) {
        orderedFixCheckIds.add(check.id);
        unlockedByCheckId[check.id] = const [];
      }
    }

    final summaryText = problems.isEmpty
        ? 'All features available'
        : problems.length == 1
        ? '1 feature needs attention'
        : '${problems.length} features need attention';

    final hasUnavailable = problems.any(
      (f) => f.status == FeatureHealthStatus.unavailable,
    );
    final summaryIcon = problems.isEmpty
        ? QuarkIcons.check_circle_outline
        : hasUnavailable
        ? QuarkIcons.error_outline
        : QuarkIcons.warning_amber;
    final summaryColor = problems.isEmpty
        ? tokens.success
        : hasUnavailable
        ? tokens.error
        : tokens.warning;

    final recheckCallback = onRecheck;
    final timestamp = checkedAt;

    return QuarkSection(
      title: 'Features',
      actions: [
        if (recheckCallback != null)
          OutlinedButton.icon(
            key: const ValueKey('features_recheck_button'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: isRechecking ? null : recheckCallback,
            icon: isRechecking
                ? const QuarkLoader(size: 16)
                : const Icon(QuarkIcons.refresh, size: 18),
            label: Text(isRechecking ? 'Checking…' : 'Re-check'),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'What this Quark can do with the software it has installed.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.secondaryForeground,
            ),
          ),
          SizedBox(height: tokens.spacingSm),
          Wrap(
            spacing: tokens.spacingMd,
            runSpacing: tokens.spacingXs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(summaryIcon, size: 18, color: summaryColor),
                  SizedBox(width: tokens.spacingXs),
                  Flexible(
                    child: Text(
                      summaryText,
                      key: const ValueKey('features_summary'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.foreground,
                      ),
                    ),
                  ),
                ],
              ),
              if (timestamp != null)
                Text(
                  _formatLastChecked(timestamp),
                  key: const ValueKey('features_last_checked'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
            ],
          ),
          if (problems.isNotEmpty) ...[
            SizedBox(height: tokens.spacingMd),
            for (var i = 0; i < problems.length; i++) ...[
              if (i > 0) SizedBox(height: tokens.spacingSm),
              FeatureProblemTile(feature: problems[i]),
            ],
          ],
          if (orderedFixCheckIds.isNotEmpty) ...[
            SizedBox(height: tokens.spacingMd),
            Text(
              'How to fix',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.secondaryForeground,
              ),
            ),
            SizedBox(height: tokens.spacingSm),
            for (var i = 0; i < orderedFixCheckIds.length; i++) ...[
              if (i > 0) SizedBox(height: tokens.spacingSm),
              FeatureFixCard(
                check: checksById[orderedFixCheckIds[i]]!,
                unlockedFeatures: unlockedByCheckId[orderedFixCheckIds[i]]!,
                onCopyCommand: onCopyCommand,
                clipboardUnavailableReason: clipboardUnavailableReason,
              ),
            ],
          ],
          if (working.isNotEmpty) ...[
            SizedBox(height: tokens.spacingMd),
            FeatureWorkingExpander(
              features: working,
              expanded: workingExpanded,
              onToggle: onToggleWorking,
            ),
          ],
        ],
      ),
    );
  }
}
