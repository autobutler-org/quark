import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_danger_button.dart';
import '../core/quark_dropdown_field.dart';
import '../core/quark_loader.dart';
import '../models/version_retention_usage.dart';
import '../theme/quark_tokens.dart';

/// How long one folder keeps the automatic versions of its files, and the
/// space they use: two choices, how many versions and for how many days, a
/// sentence saying what saving them removes, and the button that saves.
///
/// Retention deletes, so the panel says plainly what will go before the
/// button is pressed. With [removes] holding versions, the sentence counts
/// them, the files and the space they free, and names any file deleted for
/// good whose whole history goes with it; the button is a
/// [QuarkDangerButton] that says how many it removes. With nothing to
/// remove it says so and the button is a plain Save. While [removes] is
/// unknown, because [isPreviewing] or the choices are unchanged, the button
/// is dimmed.
///
/// It never loads and never saves: the caller hands it the choices, [usage]
/// and [removes], and decides what [onSave] does. Until the first load is
/// in, [isLoading] draws a loader in place of the choices. [error] and
/// [notice] are sentences the caller wrote. The panel does not scroll; show
/// it in a `QuarkSheet`, which does.
///
/// Key prefixes: `version_retention_panel` on the panel,
/// `version_retention_usage` on the usage sentence,
/// `version_retention_max_versions` and `version_retention_max_age` on the
/// two choices, `version_retention_impact` on the removal sentence and
/// `version_retention_save` on the button.
///
/// ```dart
/// VersionRetentionPanel(
///   maxVersions: controller.maxVersions,
///   maxAgeDays: controller.maxAgeDays,
///   defaultMaxVersions: 50,
///   defaultMaxAgeDays: 90,
///   usage: controller.usage,
///   removes: controller.removes,
///   isLoading: !controller.hasLoaded,
///   isPreviewing: controller.isPreviewing,
///   canSave: controller.isChanged,
///   onMaxVersionsChanged: controller.setMaxVersions,
///   onMaxAgeDaysChanged: controller.setMaxAgeDays,
///   onSave: confirmAndSave,
/// )
/// ```
class VersionRetentionPanel extends StatelessWidget {
  /// Creates the panel showing [maxVersions] and [maxAgeDays].
  const VersionRetentionPanel({
    required this.maxVersions,
    required this.maxAgeDays,
    required this.defaultMaxVersions,
    required this.defaultMaxAgeDays,
    this.versionChoices = const [5, 10, 20, 50, 100, 200],
    this.dayChoices = const [7, 30, 90, 180, 365, 730, 1825],
    this.usage,
    this.removes,
    this.isLoading = false,
    this.isPreviewing = false,
    this.isSaving = false,
    this.canSave = false,
    this.error,
    this.notice,
    this.onMaxVersionsChanged,
    this.onMaxAgeDaysChanged,
    this.onSave,
    super.key,
  });

  /// How many automatic versions of each file are kept, as chosen now.
  final int maxVersions;

  /// How many days an automatic version is kept, as chosen now.
  final int maxAgeDays;

  /// What [maxVersions] is for a folder that chose nothing, marked
  /// "(default)" in its list.
  final int defaultMaxVersions;

  /// What [maxAgeDays] is for a folder that chose nothing, marked
  /// "(default)" in its list.
  final int defaultMaxAgeDays;

  /// The counts offered. [maxVersions] and [defaultMaxVersions] are always
  /// offered too.
  final List<int> versionChoices;

  /// The day counts offered. A whole number of years reads as years.
  /// [maxAgeDays] and [defaultMaxAgeDays] are always offered too.
  final List<int> dayChoices;

  /// What the folder's versions use now. Null says nothing.
  final VersionRetentionUsage? usage;

  /// What saving the choices removes. Null while it is unknown.
  final VersionRetentionUsage? removes;

  /// Whether the first load is still out: a loader stands in for the
  /// choices.
  final bool isLoading;

  /// Whether [removes] is being worked out for the choices now.
  final bool isPreviewing;

  /// Whether a save is in flight; the button shows a loader.
  final bool isSaving;

  /// Whether the choices differ from what the folder keeps now. False dims
  /// the button and leaves the removal sentence out.
  final bool canSave;

  /// What went wrong, as a sentence the caller wrote. Null for nothing.
  final String? error;

  /// What just went right, such as a finished save. Null for nothing.
  final String? notice;

  /// Called with the count picked. Null disables the choice.
  final ValueChanged<int>? onMaxVersionsChanged;

  /// Called with the day count picked. Null disables the choice.
  final ValueChanged<int>? onMaxAgeDaysChanged;

  /// Called when the button is tapped. The panel does not ask first; the
  /// caller does. Null dims the button.
  final VoidCallback? onSave;

  /// "1 version" or "3 versions": [noun] with an s unless [count] is one.
  static String count(int count, String noun) =>
      '$count $noun${count == 1 ? '' : 's'}';

  /// "30 days", or "2 years" for a whole number of years.
  static String days(int days) =>
      days % 365 == 0 ? count(days ~/ 365, 'year') : count(days, 'day');

  /// The sentence saying what [usage] uses.
  static String usageSentence(VersionRetentionUsage usage) =>
      usage.versions == 0
      ? 'No file in this folder has saved versions yet.'
      : 'Versions of files in this folder use ${usage.sizeLabel}: '
            '${count(usage.versions, 'version')} of '
            '${count(usage.files, 'file')}.';

  /// The sentence saying what saving removes.
  static String impactSentence(VersionRetentionUsage removes) {
    if (removes.versions == 0) return 'Saving removes nothing now.';
    final deleted = removes.deletedFiles;
    return 'Saving removes ${count(removes.versions, 'version')} from '
        '${count(removes.files, 'file')} and frees ${removes.sizeLabel}.'
        '${deleted == 0 ? '' : ' That includes every version of ${count(deleted, 'file')} deleted for good.'}'
        ' This cannot be undone.';
  }

  static List<int> _choices(List<int> offered, int current, int fallback) =>
      ({...offered, current, fallback}.toList()..sort());

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: tokens.secondaryForeground,
    );
    final usage = this.usage;
    final removes = this.removes;
    final error = this.error;
    final notice = this.notice;
    final onSave = this.onSave;
    final onMaxVersionsChanged = this.onMaxVersionsChanged;
    final onMaxAgeDaysChanged = this.onMaxAgeDaysChanged;
    final ready = canSave && !isPreviewing && !isSaving && removes != null;
    final destructive = removes != null && removes.versions > 0;
    final save = ready ? onSave : null;

    return Column(
      key: const ValueKey('version_retention_panel'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Quark keeps automatic versions of the files directly in this '
          'folder for as long as you choose. Named versions are kept, and so '
          "is each file's newest version.",
          style: muted,
        ),
        if (usage != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Text(
              usageSentence(usage),
              key: const ValueKey('version_retention_usage'),
            ),
          ),
        if (error != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Semantics(
              liveRegion: true,
              child: Text(error, style: TextStyle(color: tokens.error)),
            ),
          ),
        if (notice != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Semantics(
              liveRegion: true,
              child: Text(notice, style: TextStyle(color: tokens.success)),
            ),
          ),
        SizedBox(height: tokens.spacingMd),
        if (isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(child: QuarkLoader()),
          )
        else ...[
          QuarkDropdownField<int>(
            key: const ValueKey('version_retention_max_versions'),
            labelText: 'Keep up to',
            initialValue: maxVersions,
            items: [
              for (final n in _choices(
                versionChoices,
                maxVersions,
                defaultMaxVersions,
              ))
                DropdownMenuItem(
                  value: n,
                  child: Text(
                    '${count(n, 'automatic version')} per file'
                    '${n == defaultMaxVersions ? ' (default)' : ''}',
                  ),
                ),
            ],
            onChanged: onMaxVersionsChanged == null || isSaving
                ? null
                : (n) {
                    if (n != null) onMaxVersionsChanged(n);
                  },
          ),
          SizedBox(height: tokens.spacingMd),
          QuarkDropdownField<int>(
            key: const ValueKey('version_retention_max_age'),
            labelText: 'Keep each for',
            initialValue: maxAgeDays,
            items: [
              for (final d in _choices(
                dayChoices,
                maxAgeDays,
                defaultMaxAgeDays,
              ))
                DropdownMenuItem(
                  value: d,
                  child: Text(
                    '${days(d)}${d == defaultMaxAgeDays ? ' (default)' : ''}',
                  ),
                ),
            ],
            onChanged: onMaxAgeDaysChanged == null || isSaving
                ? null
                : (d) {
                    if (d != null) onMaxAgeDaysChanged(d);
                  },
          ),
          if (canSave)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingMd),
              child: Semantics(
                liveRegion: true,
                child: isPreviewing || removes == null
                    ? Row(
                        key: const ValueKey('version_retention_impact'),
                        children: [
                          const QuarkLoader(size: 16),
                          SizedBox(width: tokens.spacingSm),
                          Expanded(
                            child: Text(
                              'Checking what this removes…',
                              style: muted,
                            ),
                          ),
                        ],
                      )
                    : Text(
                        impactSentence(removes),
                        key: const ValueKey('version_retention_impact'),
                        style: destructive
                            ? TextStyle(color: tokens.error)
                            : null,
                      ),
              ),
            ),
          if (destructive && canSave)
            QuarkDangerButton(
              key: const ValueKey('version_retention_save'),
              icon: QuarkIcons.delete_outline,
              label: 'Remove ${count(removes.versions, 'version')} and save',
              onPressed: save,
            )
          else
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingMd),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton(
                  key: const ValueKey('version_retention_save'),
                  onPressed: save,
                  child: isSaving
                      ? const QuarkLoader(size: 20)
                      : const Text('Save'),
                ),
              ),
            ),
        ],
      ],
    );
  }
}
