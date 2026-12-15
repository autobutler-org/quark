import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/phone_free_up_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_ledger.dart';

/// Freeing up space on the phone (#4168), over a fake library, ledger and
/// Quark.
void main() {
  final now = DateTime(2026, 12, 3, 9);
  final old = now.subtract(const Duration(days: 90));
  final recent = now.subtract(const Duration(days: 3));

  late List<PhoneBackupAsset> library;
  late InMemoryPhoneBackupLedger ledger;
  late Set<String> quarkHolds;
  late List<List<String>> asked;
  late List<List<String>> deleteRequests;
  late PhoneFreeUpDeletion Function(List<String> ids) phoneAnswers;
  late String accountKey;
  late bool quarkUnreachable;

  setUp(() {
    library = [];
    ledger = InMemoryPhoneBackupLedger();
    quarkHolds = {};
    asked = [];
    deleteRequests = [];
    phoneAnswers = PhoneFreeUpDeleted.new;
    accountKey = 'quark-ada';
    quarkUnreachable = false;
  });

  /// Puts [id] on the phone, backed up when [backedUp], with the Quark
  /// holding its hash when [onQuark].
  void add(
    String id, {
    DateTime? created,
    bool favorite = false,
    bool backedUp = true,
    bool onQuark = true,
    int size = 1000,
  }) {
    final modified = DateTime(2024);
    library.add(
      PhoneBackupAsset(
        id: id,
        modified: modified,
        created: created ?? old,
        isFavorite: favorite,
      ),
    );
    if (backedUp) {
      ledger.entries[(id, PhoneBackupFile.mainPart)] = PhoneBackupLedgerEntry(
        assetId: id,
        part: PhoneBackupFile.mainPart,
        modified: modified,
        size: size,
        sha256: 'sha-$id',
        path: 'users/ada/Phone backup/Pixel 8/$id.jpg',
      );
    }
    if (onQuark) quarkHolds.add('sha-$id');
  }

  PhoneFreeUpController build() {
    final controller = PhoneFreeUpController(
      listAssets: () async => List.of(library),
      openLedger: (_) async => ledger,
      knownHashes: (hashes) async {
        asked.add(hashes);
        if (quarkUnreachable) throw Exception('no route to host');
        return hashes.where(quarkHolds.contains).toSet();
      },
      deleteAssets: (ids) async {
        deleteRequests.add(ids);
        final answer = phoneAnswers(ids);
        if (answer is PhoneFreeUpDeleted) {
          library.removeWhere((asset) => answer.ids.contains(asset.id));
        }
        return answer;
      },
      account: () => (key: accountKey, home: '/users/ada'),
      now: () => now,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('offers only what the ledger holds as it is now', () async {
    add('a', size: 3000);
    add('b', backedUp: false);
    add('c', size: 2000);
    // Edited on the phone since it was backed up.
    library[2] = PhoneBackupAsset(
      id: 'c',
      modified: DateTime(2025),
      created: old,
    );
    final controller = build();

    await controller.check();

    expect(controller.phase, PhoneFreeUpPhase.ready);
    expect(controller.candidates.map((c) => c.asset.id), ['a']);
    expect(controller.count, 1);
    expect(controller.bytes, 3000);
  });

  test('defaults to items older than 30 days', () async {
    add('old', created: old);
    add('recent', created: recent);
    final controller = build();
    await controller.check();

    expect(controller.scope, PhoneFreeUpScope.olderThan30Days);
    expect(controller.candidates.map((c) => c.asset.id), ['old']);

    controller.setScope(PhoneFreeUpScope.everything);
    expect(controller.candidates.map((c) => c.asset.id), ['old', 'recent']);
  });

  test('leaves favorites out unless asked to include them', () async {
    add('plain');
    add('loved', favorite: true);
    final controller = build();
    await controller.check();

    expect(controller.includeFavorites, isFalse);
    expect(controller.candidates.map((c) => c.asset.id), ['plain']);

    await controller.freeUp();
    expect(deleteRequests.single, ['plain']);
    expect(library.map((a) => a.id), ['loved']);

    controller.setIncludeFavorites(true);
    expect(controller.phase, PhoneFreeUpPhase.ready);
    expect(controller.candidates.map((c) => c.asset.id), ['loved']);
  });

  test(
    'never deletes an asset the Quark does not confirm at deletion time',
    () async {
      add('a');
      add('b');
      final controller = build();
      await controller.check();
      expect(controller.count, 2);

      // Removed from the Quark between the check and the deletion.
      quarkHolds.remove('sha-b');
      await controller.freeUp();

      expect(asked.last, containsAll(['sha-a', 'sha-b']));
      expect(deleteRequests.single, ['a']);
      expect(controller.phase, PhoneFreeUpPhase.freed);
      expect(controller.freedCount, 1);
      expect(controller.freedBytes, 1000);
      expect(library.map((a) => a.id), ['b']);
    },
  );

  test('confirms at check and asks once more just before deleting', () async {
    add('a');
    final controller = build();
    await controller.check();
    expect(asked, [
      ['sha-a'],
    ]);

    await controller.freeUp();

    expect(asked, [
      ['sha-a'],
      ['sha-a'],
    ]);
  });

  test(
    'a Live Photo is not offered when either file is missing on the Quark (#4736)',
    () async {
      final modified = DateTime(2024);
      library.add(
        PhoneBackupAsset(
          id: 'live',
          modified: modified,
          created: old,
          isLivePhoto: true,
        ),
      );
      for (final part in [PhoneBackupFile.mainPart, PhoneBackupFile.livePart]) {
        ledger.entries[('live', part)] = PhoneBackupLedgerEntry(
          assetId: 'live',
          part: part,
          modified: modified,
          size: 500,
          sha256: 'sha-live-$part',
          path: '',
        );
      }
      quarkHolds.add('sha-live-');
      final controller = build();

      await controller.check();

      expect(controller.phase, PhoneFreeUpPhase.ready);
      expect(controller.candidates, isEmpty);
      expect(controller.bytes, 0);
    },
  );

  test(
    'a Live Photo goes only when the Quark still holds both files at deletion time',
    () async {
      final modified = DateTime(2024);
      library.add(
        PhoneBackupAsset(
          id: 'live',
          modified: modified,
          created: old,
          isLivePhoto: true,
        ),
      );
      for (final part in [PhoneBackupFile.mainPart, PhoneBackupFile.livePart]) {
        ledger.entries[('live', part)] = PhoneBackupLedgerEntry(
          assetId: 'live',
          part: part,
          modified: modified,
          size: 500,
          sha256: 'sha-live-$part',
          path: '',
        );
        quarkHolds.add('sha-live-$part');
      }
      final controller = build();
      await controller.check();
      expect(controller.bytes, 1000);

      quarkHolds.remove('sha-live-${PhoneBackupFile.livePart}');
      await controller.freeUp();

      expect(deleteRequests, isEmpty);
      expect(controller.phase, PhoneFreeUpPhase.unconfirmed);
    },
  );

  test('deletes nothing when the Quark cannot be asked', () async {
    add('a');
    final controller = build();
    await controller.check();
    quarkUnreachable = true;

    await controller.freeUp();

    expect(deleteRequests, isEmpty);
    expect(controller.phase, PhoneFreeUpPhase.failed);
    expect(library, hasLength(1));
  });

  test('a canceled OS prompt deletes nothing and records nothing', () async {
    add('a');
    add('b');
    phoneAnswers = (_) => const PhoneFreeUpDeleted([]);
    final controller = build();
    await controller.check();
    final ledgerBefore = Map.of(ledger.entries);

    await controller.freeUp();

    expect(deleteRequests.single, ['a', 'b']);
    expect(controller.phase, PhoneFreeUpPhase.canceled);
    expect(controller.freedCount, 0);
    expect(controller.freedBytes, 0);
    expect(library, hasLength(2));
    expect(ledger.entries, ledgerBefore);
    expect(controller.count, 2, reason: 'still offered for another try');
  });

  test('a phone with no trash deletes nothing', () async {
    add('a');
    phoneAnswers = (_) => const PhoneFreeUpUnsupported();
    final controller = build();
    await controller.check();

    await controller.freeUp();

    expect(controller.phase, PhoneFreeUpPhase.unsupported);
    expect(library, hasLength(1));
  });

  test('reports what the phone actually removed', () async {
    add('a', size: 4000);
    add('b', size: 6000);
    // The phone removed only one of the two it was asked about, and named
    // one it was never asked about.
    phoneAnswers = (_) => const PhoneFreeUpDeleted(['b', 'stranger']);
    final controller = build();
    await controller.check();
    expect(controller.bytes, 10000);

    await controller.freeUp();

    expect(controller.phase, PhoneFreeUpPhase.freed);
    expect(controller.freedCount, 1);
    expect(controller.freedBytes, 6000);
    expect(controller.candidates.map((c) => c.asset.id), ['a']);
  });

  test('never deletes more than the check offered', () async {
    add('a');
    final controller = build();
    await controller.check();
    // Backed up after the check, so the person was never told about it.
    add('late');

    await controller.freeUp();

    expect(deleteRequests.single, ['a']);
  });

  test('an asset edited after the check is not deleted', () async {
    add('a');
    add('b');
    final controller = build();
    await controller.check();
    library[1] = PhoneBackupAsset(
      id: 'b',
      modified: DateTime(2026),
      created: old,
    );

    await controller.freeUp();

    expect(deleteRequests.single, ['a']);
  });

  test(
    'a different account signed in since the check deletes nothing',
    () async {
      add('a');
      final controller = build();
      await controller.check();
      accountKey = 'quark-bob';

      await controller.freeUp();

      expect(deleteRequests, isEmpty);
      expect(asked, [
        ['sha-a'],
      ], reason: 'freeUp asks nothing after account switch');
    },
  );

  test(
    'excludes a backed-up file deleted on the Quark during check (#4736)',
    () async {
      add('photo', onQuark: true);
      add('video', onQuark: false, backedUp: true);
      final controller = build();

      await controller.check();

      expect(controller.phase, PhoneFreeUpPhase.ready);
      expect(controller.candidates.map((c) => c.asset.id), ['photo']);
    },
  );

  test(
    'fails and offers nothing during check when the Quark is unreachable (#4736)',
    () async {
      add('a');
      quarkUnreachable = true;
      final controller = build();

      await controller.check();

      expect(controller.phase, PhoneFreeUpPhase.failed);
      expect(controller.candidates, isEmpty);
      expect(controller.count, 0);

      controller.setScope(PhoneFreeUpScope.everything);
      expect(controller.phase, PhoneFreeUpPhase.failed);
      expect(controller.count, 0);
    },
  );

  test('check batches more than 1000 hashes (#4736)', () async {
    for (var i = 0; i < 1250; i++) {
      add('item-$i', onQuark: i != 1200);
    }
    final controller = build();

    await controller.check();

    expect(asked.map((b) => b.length), [1000, 250]);
    expect(controller.phase, PhoneFreeUpPhase.ready);
    expect(controller.count, 1249);
    expect(
      controller.candidates.any((c) => c.asset.id == 'item-1200'),
      isFalse,
    );
  });
}
