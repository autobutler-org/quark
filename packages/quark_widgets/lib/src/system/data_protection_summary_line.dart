import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'data_protection_level.dart';

/// One plain line, readable by every account, saying whether the files are
/// safe (#4447): "Two copies. Last checked Tuesday." or "Only on this
/// Quark."
///
/// [copies] is how many backup copies of the least protected drive count,
/// and [lastCheckedAt] when those copies were last checked and passed; both
/// are the Quark's, passed through. The shield wears [level]'s color. A check
/// today reads "today", yesterday "yesterday", within the week the weekday,
/// and older the date. Copies with no check time read "Not checked yet."
///
/// [onTap] opens wherever the backups are looked after; null draws the line
/// as plain text, as for an account that cannot change them.
///
/// Key prefixes: `data_protection_summary_line` on the line.
///
/// ```dart
/// DataProtectionSummaryLine(
///   level: DataProtectionLevel.protected,
///   copies: 2,
///   lastCheckedAt: DateTime(2026, 12, 8, 3),
///   onTap: openStorage,
/// )
/// ```
class DataProtectionSummaryLine extends StatelessWidget {
  /// Creates the line for [copies] counting copies checked at
  /// [lastCheckedAt].
  const DataProtectionSummaryLine({
    required this.level,
    required this.copies,
    this.lastCheckedAt,
    this.now,
    this.onTap,
    super.key,
  });

  /// The Quark's protection level, which colors the shield.
  final DataProtectionLevel level;

  /// How many backup copies count. Zero reads "Only on this Quark."
  final int copies;

  /// When every counting copy was last checked and passed. Null when one
  /// was never checked.
  final DateTime? lastCheckedAt;

  /// The moment to measure [lastCheckedAt] from. Null is the current time;
  /// tests and the gallery pass one so the words stay put.
  final DateTime? now;

  /// Called when the line is tapped. Null leaves it plain text.
  final VoidCallback? onTap;

  static const _counts = ['One', 'Two', 'Three', 'Four', 'Five'];
  static const _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  /// The line's words for [copies] and [lastCheckedAt] seen at [now], with
  /// older dates as [localizations] writes them.
  static String sentence({
    required int copies,
    required DateTime? lastCheckedAt,
    required DateTime now,
    required MaterialLocalizations localizations,
  }) {
    if (copies <= 0) return 'Only on this Quark.';
    final count = copies <= _counts.length ? _counts[copies - 1] : '$copies';
    final lead = '$count ${copies == 1 ? 'copy' : 'copies'}.';
    if (lastCheckedAt == null) return '$lead Not checked yet.';
    final checked = lastCheckedAt.toLocal();
    final local = now.toLocal();
    final days = DateUtils.dateOnly(
      local,
    ).difference(DateUtils.dateOnly(checked)).inDays;
    final when = switch (days) {
      <= 0 => 'today',
      1 => 'yesterday',
      < 7 => _weekdays[checked.weekday - 1],
      _ => localizations.formatShortMonthDay(checked),
    };
    return '$lead Last checked $when.';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final text = sentence(
      copies: copies,
      lastCheckedAt: lastCheckedAt,
      now: now ?? DateTime.now(),
      localizations: MaterialLocalizations.of(context),
    );
    return Semantics(
      label: 'Backups: $text',
      excludeSemantics: true,
      button: onTap != null,
      // The label replaces the tile's own semantics, its tap included, so the
      // action is handed back here for a screen reader to press.
      onTap: onTap,
      child: ListTile(
        key: const ValueKey('data_protection_summary_line'),
        dense: true,
        leading: Icon(
          QuarkIcons.shield_outlined,
          color: dataProtectionLevelColor(tokens, level),
        ),
        title: Text(text),
        onTap: onTap,
      ),
    );
  }
}
