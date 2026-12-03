import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_free_up_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/widgets/settings/phone_free_up_dialog.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// The Free up space dialog (#4168), over a controller whose phone and Quark
/// are fakes.
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);
  final now = DateTime(2026, 12, 3);
  final modified = DateTime(2024);

  final message = find.byKey(const ValueKey('phone_free_up_message'));
  final delete = find.byKey(const ValueKey('phone_free_up_delete'));
  final everything = find.byKey(const ValueKey('phone_free_up_everything'));

  late List<PhoneBackupAsset> library;
  late InMemoryPhoneBackupLedger ledger;
  late PhoneFreeUpDeletion Function(List<String> ids) phoneAnswers;

  void add(String id, DateTime created, int size) {
    library.add(PhoneBackupAsset(id: id, modified: modified, created: created));
    ledger.entries[(id, PhoneBackupFile.mainPart)] = PhoneBackupLedgerEntry(
      assetId: id,
      part: PhoneBackupFile.mainPart,
      modified: modified,
      size: size,
      sha256: 'sha-$id',
      path: '',
    );
  }

  setUp(() {
    library = [];
    ledger = InMemoryPhoneBackupLedger();
    phoneAnswers = PhoneFreeUpDeleted.new;
    add('old', DateTime(2025), 3 * 1024 * 1024);
    add('recent', now.subtract(const Duration(days: 2)), 1024 * 1024);
  });

  Future<void> pump(WidgetTester tester) async {
    final controller = PhoneFreeUpController(
      listAssets: () async => List.of(library),
      openLedger: (_) async => ledger,
      knownHashes: (hashes) async => hashes.toSet(),
      deleteAssets: (ids) async => phoneAnswers(ids),
      account: () => (key: 'quark-ada', home: '/users/ada'),
      now: () => now,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PhoneFreeUpDialog(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
  }

  String text(WidgetTester tester) => tester.widget<Text>(message).data!;

  for (final size in [narrowViewport, wideViewport]) {
    final label = size == narrowViewport ? 'narrow' : 'wide';

    testWidgets('names the count and size before deleting ($label)', (
      tester,
    ) async {
      setViewport(tester, size);
      await pump(tester);

      expect(text(tester), PhoneBackupText.freeUpConfirm(1, '3.0 MB'));
      expect(text(tester), contains('They stay on your Quark'));

      await tester.tap(everything);
      await tester.pumpAndSettle();
      expect(text(tester), PhoneBackupText.freeUpConfirm(2, '4.0 MB'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('reports what the phone removed', (tester) async {
    await pump(tester);

    await tester.tap(delete);
    await tester.pumpAndSettle();

    expect(text(tester), PhoneBackupText.freeUpDone(1, '3.0 MB'));
    expect(tester.widget<FilledButton>(delete).onPressed, isNull);
  });

  testWidgets('a canceled prompt says nothing was deleted', (tester) async {
    phoneAnswers = (_) => const PhoneFreeUpDeleted([]);
    await pump(tester);

    await tester.tap(delete);
    await tester.pumpAndSettle();

    expect(text(tester), PhoneBackupText.freeUpCanceled);
    expect(
      tester.widget<FilledButton>(delete).onPressed,
      isNotNull,
      reason: 'the person can try again',
    );
  });

  testWidgets('offers nothing when nothing is backed up', (tester) async {
    ledger.entries.clear();
    await pump(tester);

    expect(text(tester), PhoneBackupText.freeUpNothing);
    expect(tester.widget<FilledButton>(delete).onPressed, isNull);
  });
}
