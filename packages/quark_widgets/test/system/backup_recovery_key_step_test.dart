import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The Backup Recovery Key step: every word while showing, none while
/// confirming, and the typed words handed back in order.
void main() {
  const words = [
    'amber',
    'basket',
    'candle',
    'daisy',
    'ember',
    'fabric',
    'garden',
    'harbor',
    'island',
    'jacket',
    'kettle',
    'ladder',
    'marble',
    'needle',
    'orchard',
    'pebble',
  ];

  Future<void> pump(
    WidgetTester tester, {
    Size size = wideViewport,
    bool confirming = false,
    bool isSubmitting = false,
    String? error,
    VoidCallback? onContinue,
    VoidCallback? onBack,
    ValueChanged<List<String>>? onConfirm,
  }) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: BackupRecoveryKeyStep(
          words: words,
          checkIndexes: const [2, 7, 13],
          confirming: confirming,
          isSubmitting: isSubmitting,
          error: error,
          onContinue: onContinue ?? () {},
          onBack: onBack,
          onConfirm: onConfirm ?? (_) {},
        ),
      ),
      size: size,
    );
    // The loader of a busy step never settles.
    if (!isSubmitting) await tester.pumpAndSettle();
  }

  testBothViewports('shows every word, numbered', (tester, size) async {
    await pump(tester, size: size);

    for (var i = 0; i < words.length; i++) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey('backup_recovery_key_word_${i + 1}')),
          matching: find.text('${i + 1}. ${words[i]}'),
        ),
        findsOneWidget,
      );
    }
    expect(find.textContaining('nobody'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('asks three words back without showing any', (
    tester,
    size,
  ) async {
    await pump(
      tester,
      size: size,
      confirming: true,
      error: 'Word 8 does not match. Check your paper and try again.',
      onBack: () {},
    );

    for (final word in words) {
      expect(find.textContaining(word), findsNothing);
    }
    for (final n in [3, 8, 14]) {
      expect(
        find.byKey(ValueKey('backup_recovery_key_check_$n')),
        findsOneWidget,
      );
    }
    expect(
      find.byKey(const ValueKey('backup_recovery_key_error')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('I wrote it down calls onContinue', (tester) async {
    var continued = 0;
    await pump(tester, onContinue: () => continued++);

    await tester.tap(
      find.byKey(const ValueKey('backup_recovery_key_continue')),
    );
    expect(continued, 1);
  });

  testWidgets('Finish hands back the typed words, tidied', (tester) async {
    List<String>? typed;
    var back = 0;
    await pump(
      tester,
      confirming: true,
      onBack: () => back++,
      onConfirm: (value) => typed = value,
    );

    await tester.enterText(
      find.byKey(const ValueKey('backup_recovery_key_check_3')),
      ' Candle ',
    );
    await tester.enterText(
      find.byKey(const ValueKey('backup_recovery_key_check_8')),
      'harbor',
    );
    await tester.enterText(
      find.byKey(const ValueKey('backup_recovery_key_check_14')),
      'NEEDLE',
    );
    await tester.tap(find.byKey(const ValueKey('backup_recovery_key_confirm')));
    expect(typed, ['candle', 'harbor', 'needle']);

    await tester.tap(find.byKey(const ValueKey('backup_recovery_key_back')));
    expect(back, 1);
  });

  testWidgets('is disabled while saving', (tester) async {
    await pump(tester, confirming: true, isSubmitting: true, onBack: () {});

    final finish = tester.widget<FilledButton>(
      find.byKey(const ValueKey('backup_recovery_key_confirm')),
    );
    expect(finish.onPressed, isNull);
  });
}
