import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/computer_backup_status_controller.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/utils/error_text.dart';

import '../support/computer_backup_fakes.dart';

/// The list of the account's other computers (#5579).
void main() {
  late List<ComputerBackup> onQuark;
  Object? failure;
  late ComputerBackupStatusController controller;

  setUp(() {
    onQuark = [
      fakeComputerBackup('this-computer'),
      fakeComputerBackup('den', name: 'Den'),
    ];
    failure = null;
    controller = ComputerBackupStatusController(
      list: () async => failure == null ? List.of(onQuark) : throw failure!,
      remove: (id) async => failure == null
          ? onQuark.removeWhere((computer) => computer.id == id)
          : throw failure!,
      deviceId: () async => 'this-computer',
    );
    addTearDown(controller.dispose);
  });

  Iterable<String> ids() => controller.computers.map((c) => c.id);

  test('lists the others, not this one', () async {
    expect(controller.isEmpty, isTrue);
    await controller.load();
    expect(ids(), ['den']);
  });

  test('keeps the list when it cannot be read again', () async {
    await controller.load();
    failure = Exception('no route');
    await controller.load();
    expect(ids(), ['den']);
    expect(controller.error, failure);
    expect(controller.errorAction, 'load your computers');
  });

  test('a Quark without the list has no computers', () async {
    failure = ApiException(404, 'list');
    await controller.load();
    expect(controller.isEmpty, isTrue);
  });

  test('takes a computer off the list', () async {
    await controller.load();
    final removal = controller.forget('den');
    expect(controller.forgettingId, 'den');
    await removal;
    expect(controller.isEmpty, isTrue);
    expect(onQuark.map((c) => c.id), ['this-computer']);
    expect(controller.forgettingId, isNull);
  });

  test('says when a computer cannot be removed, unless it is gone', () async {
    await controller.load();
    failure = ApiException(500, 'remove');
    await controller.forget('den');
    expect(ids(), ['den']);
    expect(controller.errorAction, 'remove the computer');

    failure = ApiException(404, 'remove');
    await controller.forget('den');
    expect(controller.isEmpty, isTrue);
  });
}
