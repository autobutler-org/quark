import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The one line about backups every account reads: how many copies count and
/// when they were last checked, in plain words.
void main() {
  final now = DateTime(2026, 12, 10, 9); // A Thursday.
  const localizations = DefaultMaterialLocalizations();

  String sentence(int copies, DateTime? checkedAt) =>
      DataProtectionSummaryLine.sentence(
        copies: copies,
        lastCheckedAt: checkedAt,
        now: now,
        localizations: localizations,
      );

  test('words the copies and the last check', () {
    expect(sentence(0, null), 'Only on this Quark.');
    expect(sentence(0, now), 'Only on this Quark.');
    expect(sentence(1, null), 'One copy. Not checked yet.');
    expect(
      sentence(2, DateTime(2026, 12, 10, 3)),
      'Two copies. Last checked today.',
    );
    expect(
      sentence(2, DateTime(2026, 12, 9, 23)),
      'Two copies. Last checked yesterday.',
    );
    expect(
      sentence(2, DateTime(2026, 12, 8, 3)),
      'Two copies. Last checked Tuesday.',
    );
    expect(
      sentence(3, DateTime(2026, 12, 4, 3)),
      'Three copies. Last checked Friday.',
    );
    expect(
      sentence(7, DateTime(2026, 12, 3, 3)),
      '7 copies. Last checked Dec 3.',
    );
  });

  testBothViewports('shows the sentence on one line with a shield', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      DataProtectionSummaryLine(
        level: DataProtectionLevel.protected,
        copies: 2,
        lastCheckedAt: DateTime(2026, 12, 8, 3),
        now: now,
      ),
      size: size,
    );

    expect(find.text('Two copies. Last checked Tuesday.'), findsOneWidget);
    final icon = tester.widget<Icon>(find.byType(Icon));
    expect(
      icon.color,
      dataProtectionLevelColor(QuarkTokens.dark, DataProtectionLevel.protected),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('reads as backups to a screen reader and taps through', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    var taps = 0;
    await pumpAt(
      tester,
      DataProtectionSummaryLine(
        level: DataProtectionLevel.unprotected,
        copies: 0,
        now: now,
        onTap: () => taps++,
      ),
    );

    expect(
      find.bySemanticsLabel('Backups: Only on this Quark.'),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('data_protection_summary_line')),
    );
    expect(taps, 1);
    handle.dispose();
  });
}
