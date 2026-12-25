import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/utils/offsite_backup_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #5387: the off-site copy's status in plain words.
void main() {
  const localizations = DefaultMaterialLocalizations();
  final now = DateTime(2026, 12, 3, 9);

  OffsiteBackupStatus status(
    OffsiteCopyState state, {
    DateTime? lastCopyAt,
    DateTime? nextCopyAt,
    OffsiteFailure? failure,
    bool needsAccessKeys = false,
  }) => OffsiteBackupStatus(
    configured: state != OffsiteCopyState.notSetUp,
    state: state,
    lastCopyAt: lastCopyAt,
    nextCopyAt: nextCopyAt,
    failure: failure,
    needsAccessKeys: needsAccessKeys,
  );

  String headline(OffsiteBackupStatus s) =>
      OffsiteBackupText.headline(s, now, localizations);
  String detail(OffsiteBackupStatus s) =>
      OffsiteBackupText.detail(s, now, localizations);

  test('says when the last copy was', () {
    expect(
      headline(
        status(
          OffsiteCopyState.current,
          lastCopyAt: DateTime(2026, 12, 3, 3, 12),
        ),
      ),
      'Last copy: today at 3:12 AM',
    );
    expect(
      headline(
        status(
          OffsiteCopyState.behind,
          lastCopyAt: DateTime(2026, 12, 2, 23, 5),
        ),
      ),
      'Last copy: yesterday at 11:05 PM',
    );
    expect(
      headline(
        status(OffsiteCopyState.behind, lastCopyAt: DateTime(2026, 11, 1, 3)),
      ),
      'Last copy: Sunday, November 1, 2026',
    );
  });

  test('says there is no copy yet without claiming one', () {
    expect(headline(status(OffsiteCopyState.notSetUp)), 'Not set up');
    expect(headline(status(OffsiteCopyState.waiting)), 'No copy yet');
    expect(headline(status(OffsiteCopyState.copying)), 'Making the first copy');
    expect(
      headline(status(OffsiteCopyState.paused)),
      'The first copy is partly done',
    );
  });

  test('says when the next copy is', () {
    expect(
      detail(
        status(
          OffsiteCopyState.current,
          lastCopyAt: DateTime(2026, 12, 3, 3),
          nextCopyAt: DateTime(2026, 12, 4, 1),
        ),
      ),
      'Next copy tomorrow at 1:00 AM.',
    );
  });

  test('a failure says what to do and keeps the last good copy in view', () {
    final failed = status(
      OffsiteCopyState.failed,
      failure: OffsiteFailure.signIn,
      lastCopyAt: DateTime(2026, 12, 2, 3),
    );

    expect(headline(failed), 'The copy has stopped');
    expect(detail(failed), contains('did not accept the keys'));
    expect(detail(failed), contains('Last copy: yesterday at 3:00 AM.'));
    expect(OffsiteBackupText.tone(failed), OffsiteBackupTone.problem);

    final retrying = status(
      OffsiteCopyState.retrying,
      failure: OffsiteFailure.unreachable,
    );
    expect(detail(retrying), contains('try again by itself'));
    expect(OffsiteBackupText.tone(retrying), OffsiteBackupTone.attention);
  });

  test('every failure has advice free of storage jargon', () {
    for (final failure in [...OffsiteFailure.values, null]) {
      final advice = OffsiteBackupText.failureAdvice(failure);

      expect(advice, isNotEmpty);
      for (final jargon in ['S3', 'restic', 'repository', 'snapshot', '403']) {
        expect(advice, isNot(contains(jargon)), reason: '$failure');
      }
    }
  });

  test('asks for the keys again when the Quark lost them', () {
    final lost = status(OffsiteCopyState.current, needsAccessKeys: true);

    expect(detail(lost), contains('needs the keys'));
    expect(OffsiteBackupText.tone(lost), OffsiteBackupTone.problem);
  });

  test('every state has a headline, a detail and a tone', () {
    for (final state in OffsiteCopyState.values) {
      final s = status(state);

      expect(headline(s), isNotEmpty);
      expect(detail(s), isNotEmpty);
      OffsiteBackupText.tone(s);
    }
    expect(
      OffsiteBackupText.tone(status(OffsiteCopyState.current)),
      OffsiteBackupTone.good,
    );
  });
}
