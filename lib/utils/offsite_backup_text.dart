import 'package:material_ui/material_ui.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The words for the off-site copy (#5387): the card's "last copy" line, what
/// happens next, and what to do about a failure, with no storage jargon.
/// The card on the Storage tab and the notification list both read them.
abstract final class OffsiteBackupText {
  /// What to do about [failure], as one or two sentences.
  static String failureAdvice(OffsiteFailure? failure) => switch (failure) {
    OffsiteFailure.signIn =>
      'Your storage provider did not accept the keys. Choose Change and '
          'enter them again.',
    OffsiteFailure.bucket =>
      'The bucket could not be found, or the keys are not allowed to use '
          'it. Check it with your storage provider, then choose Change.',
    OffsiteFailure.full =>
      'Your storage is full, or your provider has stopped accepting '
          'uploads. Check your account with them.',
    OffsiteFailure.unreachable =>
      'Quark could not reach your storage provider. Check that your '
          'internet is working.',
    OffsiteFailure.key =>
      'This Quark can no longer open the copy. Choose Change and set it up '
          'again.',
    OffsiteFailure.other || null =>
      'Something went wrong while copying. Choose Back up now to try again.',
  };

  /// "today at 3:12 AM", "yesterday at 3:12 AM" or "Tuesday, December 1, 2026", for [at]
  /// as seen at [now]. Both are local times.
  static String when(
    DateTime at,
    DateTime now,
    MaterialLocalizations localizations,
  ) {
    final time = localizations.formatTimeOfDay(TimeOfDay.fromDateTime(at));
    final days = DateUtils.dateOnly(now).difference(DateUtils.dateOnly(at));
    return switch (days.inDays) {
      0 => 'today at $time',
      1 => 'yesterday at $time',
      -1 => 'tomorrow at $time',
      _ => localizations.formatFullDate(at),
    };
  }

  /// The card's first line for [status] at [now].
  static String headline(
    OffsiteBackupStatus status,
    DateTime now,
    MaterialLocalizations localizations,
  ) {
    final lastCopyAt = status.lastCopyAt;
    final last = lastCopyAt == null
        ? null
        : when(lastCopyAt, now, localizations);
    return switch (status.state) {
      OffsiteCopyState.notSetUp => 'Not set up',
      OffsiteCopyState.copying when last == null => 'Making the first copy',
      OffsiteCopyState.copying => 'Copying now. Last copy: $last',
      OffsiteCopyState.paused when last == null =>
        'The first copy is partly done',
      OffsiteCopyState.failed => 'The copy has stopped',
      OffsiteCopyState.retrying => 'The last copy did not finish',
      _ when last == null => 'No copy yet',
      _ => 'Last copy: $last',
    };
  }

  /// The card's second line for [status] at [now]: what happens next, or
  /// what to do.
  static String detail(
    OffsiteBackupStatus status,
    DateTime now,
    MaterialLocalizations localizations,
  ) {
    final nextCopyAt = status.nextCopyAt;
    final lastCopyAt = status.lastCopyAt;
    final next = nextCopyAt == null
        ? 'Quark will copy again soon.'
        : 'Next copy ${when(nextCopyAt, now, localizations)}.';
    final last = lastCopyAt == null
        ? ''
        : ' Last copy: ${when(lastCopyAt, now, localizations)}.';
    if (status.needsAccessKeys) {
      return 'Quark needs the keys for your storage again. Choose Change '
          'and enter them.';
    }
    return switch (status.state) {
      OffsiteCopyState.notSetUp =>
        'Keep a locked copy of everything somewhere other than your home, '
            'in case of fire, flood or theft.',
      OffsiteCopyState.waiting => 'The first copy has not started yet. $next',
      OffsiteCopyState.copying when lastCopyAt == null =>
        'The first copy sends everything and can take days or weeks. You '
            'can keep using Quark.',
      OffsiteCopyState.copying => 'Only what changed is being sent.',
      OffsiteCopyState.paused =>
        'Quark stopped for the day so your internet stays free. It picks '
            'up where it left off. $next',
      OffsiteCopyState.current => next,
      OffsiteCopyState.behind =>
        'That is longer ago than it should be. Leave your Quark on and '
            'connected. $next',
      OffsiteCopyState.retrying =>
        '${failureAdvice(status.failure)} Quark will try again by '
            'itself.$last',
      OffsiteCopyState.failed => '${failureAdvice(status.failure)}$last',
    };
  }

  /// The color of the card's dot for [status].
  static OffsiteBackupTone tone(OffsiteBackupStatus status) {
    if (status.needsAccessKeys) return OffsiteBackupTone.problem;
    return switch (status.state) {
      OffsiteCopyState.current => OffsiteBackupTone.good,
      OffsiteCopyState.failed => OffsiteBackupTone.problem,
      OffsiteCopyState.behind ||
      OffsiteCopyState.retrying => OffsiteBackupTone.attention,
      OffsiteCopyState.copying when status.lastCopyAt != null =>
        OffsiteBackupTone.good,
      _ => OffsiteBackupTone.neutral,
    };
  }
}
