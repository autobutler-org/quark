import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/version_retention_controller.dart';
import 'package:quark/models/version_retention.dart';

/// A folder's version settings (#4713): the choice starts at what the folder
/// keeps, each change asks what it would remove, an older answer never
/// overwrites a newer one, and saving reloads.
void main() {
  const kept = VersionPolicy(maxVersions: 50, maxAgeDays: 90);
  const usage = VersionUsage(files: 2, versions: 10, bytes: 4096);

  VersionRetention retention(VersionPolicy policy) => VersionRetention(
    policy: policy,
    defaults: kept,
    usage: usage,
    isCustom: policy != kept,
  );

  test('loads what the folder keeps and uses', () async {
    final controller = VersionRetentionController(
      path: 'Docs',
      loadRetention: (_) async => retention(kept),
    );
    await controller.load();

    expect(controller.draft, kept);
    expect(controller.isChanged, isFalse);
    expect(controller.usageItem?.versions, 10);
    expect(controller.usageItem?.sizeLabel, '4.0 KB');
  });

  test('a change asks what it removes; going back asks nothing', () async {
    final asked = <VersionPolicy>[];
    final controller = VersionRetentionController(
      path: 'Docs',
      loadRetention: (_) async => retention(kept),
      previewRetention: (_, policy) async {
        asked.add(policy);
        return const VersionUsage(files: 1, versions: 4, bytes: 2048);
      },
    );
    await controller.load();

    await controller.setMaxVersions(5);
    expect(controller.isChanged, isTrue);
    expect(controller.removesItem?.versions, 4);
    expect(controller.isPreviewing, isFalse);

    await controller.setMaxVersions(50);
    expect(controller.isChanged, isFalse);
    expect(controller.removes, isNull);
    expect(asked, [const VersionPolicy(maxVersions: 5, maxAgeDays: 90)]);
  });

  test('a slower answer for an older choice is dropped', () async {
    final slow = Completer<VersionUsage>();
    final controller = VersionRetentionController(
      path: 'Docs',
      loadRetention: (_) async => retention(kept),
      previewRetention: (_, policy) => policy.maxVersions == 5
          ? slow.future
          : Future.value(const VersionUsage(files: 1, versions: 1, bytes: 1)),
    );
    await controller.load();

    final first = controller.setMaxVersions(5);
    await controller.setMaxVersions(10);
    slow.complete(const VersionUsage(files: 9, versions: 99, bytes: 9));
    await first;

    expect(controller.removes?.versions, 1);
  });

  test('saving sets the choice and reloads', () async {
    var stored = kept;
    final controller = VersionRetentionController(
      path: 'Docs',
      loadRetention: (_) async => retention(stored),
      previewRetention: (_, _) async =>
          const VersionUsage(files: 0, versions: 0, bytes: 0),
      setRetention: (path, policy) async {
        expect(path, 'Docs');
        stored = policy;
      },
    );
    await controller.load();
    await controller.setMaxAgeDays(30);

    expect(await controller.save(), isNull);
    expect(stored, const VersionPolicy(maxVersions: 50, maxAgeDays: 30));
    expect(controller.retention?.isCustom, isTrue);
    expect(controller.isChanged, isFalse);
  });

  test('a failed save is returned, not thrown', () async {
    final controller = VersionRetentionController(
      path: 'Docs',
      loadRetention: (_) async => retention(kept),
      previewRetention: (_, _) async =>
          const VersionUsage(files: 0, versions: 0, bytes: 0),
      setRetention: (_, _) async => throw Exception('offline'),
    );
    await controller.load();
    await controller.setMaxVersions(5);

    expect(await controller.save(), isA<Exception>());
    expect(controller.isSaving, isFalse);
  });
}
