import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/workbook_viewer_controller.dart';
import 'package:quark/utils/error_text.dart';

Uint8List _qsheetBytes(List<Map<String, dynamic>> tabs) =>
    Uint8List.fromList(utf8.encode(jsonEncode({'tabs': tabs})));

void main() {
  final sampleBytes = _qsheetBytes([
    {
      'name': 'Budget',
      'data': {
        'rows': [
          ['Item', 'Amount'],
          ['Rent', '1200'],
        ],
      },
    },
    {
      'name': 'Summary',
      'data': {
        'rows': [
          ['Total', '1200'],
        ],
      },
    },
  ]);

  test(
    'loads workbook tabs, selects the first tab, and enables convert',
    () async {
      String? loadedPath;
      String? loadedSerial;
      final controller = WorkbookViewerController(
        path: 'finances/budget.xlsx',
        serial: 'usb-1',
        loadWorkbook: (path, {serial}) async {
          loadedPath = path;
          loadedSerial = serial;
          return sampleBytes;
        },
        convertWorkbook: (path, {serial, overwrite = false}) async =>
            'finances/budget.qsheet',
      );
      addTearDown(controller.dispose);

      expect(controller.isLoading, isTrue);
      expect(controller.canConvert, isFalse);

      await controller.load();

      expect(loadedPath, 'finances/budget.xlsx');
      expect(loadedSerial, 'usb-1');
      expect(controller.isLoading, isFalse);
      expect(controller.error, isNull);
      expect(controller.canConvert, isTrue);
      expect(controller.tabNames, ['Budget', 'Summary']);
      expect(controller.selectedIndex, 0);
      expect(controller.currentTab?.name, 'Budget');
      expect(controller.tabs[0].controller.cellAt(1, 0).value, 'Rent');
      expect(controller.tabs[1].controller.cellAt(0, 0).value, 'Total');
    },
  );

  test(
    'selectTab switches sheets, clamps bounds, and ignores no-ops',
    () async {
      final controller = WorkbookViewerController(
        path: 'budget.xlsx',
        loadWorkbook: (path, {serial}) async => sampleBytes,
        convertWorkbook: (path, {serial, overwrite = false}) async =>
            'budget.qsheet',
      );
      addTearDown(controller.dispose);

      await controller.load();
      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.selectTab(1);
      expect(controller.selectedIndex, 1);
      expect(controller.currentTab?.name, 'Summary');
      expect(notifications, 1);

      // Selecting the same tab does not notify.
      controller.selectTab(1);
      expect(notifications, 1);

      // Out-of-bounds indices clamp into range.
      controller.selectTab(-5);
      expect(controller.selectedIndex, 0);
      controller.selectTab(99);
      expect(controller.selectedIndex, 1);
    },
  );

  test('records load errors and recovers on retry', () async {
    var attempt = 0;
    final controller = WorkbookViewerController(
      path: 'budget.xlsx',
      loadWorkbook: (path, {serial}) async {
        attempt++;
        if (attempt == 1) throw const FormatException('cut off');
        return sampleBytes;
      },
      convertWorkbook: (path, {serial, overwrite = false}) async =>
          'budget.qsheet',
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.isLoading, isFalse);
    expect(controller.error, isA<FormatException>());
    expect(controller.canConvert, isFalse);
    expect(controller.tabs, isEmpty);

    await controller.load();
    expect(controller.error, isNull);
    expect(controller.canConvert, isTrue);
    expect(controller.tabNames, ['Budget', 'Summary']);
  });

  test('discards stale load responses when a newer load runs', () async {
    final first = Completer<Uint8List>();
    final second = Completer<Uint8List>();
    var calls = 0;

    final controller = WorkbookViewerController(
      path: 'budget.xlsx',
      loadWorkbook: (path, {serial}) => (++calls == 1 ? first : second).future,
      convertWorkbook: (path, {serial, overwrite = false}) async =>
          'budget.qsheet',
    );
    addTearDown(controller.dispose);

    final f1 = controller.load();
    final f2 = controller.load();

    second.complete(
      _qsheetBytes([
        {
          'name': 'Fresh',
          'data': {'rows': []},
        },
      ]),
    );
    await f2;
    expect(controller.tabNames, ['Fresh']);

    first.complete(sampleBytes);
    await f1;
    expect(controller.tabNames, ['Fresh']);
  });

  test(
    'convert tracks busy state, passes overwrite, and rethrows 409',
    () async {
      final gate = Completer<String>();
      final calls = <(String, String?, bool)>[];
      final controller = WorkbookViewerController(
        path: 'work/budget.xlsx',
        serial: 'drive-2',
        loadWorkbook: (path, {serial}) async => sampleBytes,
        convertWorkbook: (path, {serial, overwrite = false}) {
          calls.add((path, serial, overwrite));
          if (!overwrite) return gate.future;
          return Future.value('work/budget.qsheet');
        },
      );
      addTearDown(controller.dispose);

      await controller.load();

      final pending = controller.convert();
      expect(controller.isConverting, isTrue);
      expect(controller.canConvert, isFalse);

      gate.completeError(const ApiException(409, 'already exists'));
      await expectLater(pending, throwsA(isA<ApiException>()));
      expect(controller.isConverting, isFalse);
      expect(controller.canConvert, isTrue);

      final result = await controller.convert(overwrite: true);
      expect(result, 'work/budget.qsheet');
      expect(controller.isConverting, isFalse);
      expect(calls, [
        ('work/budget.xlsx', 'drive-2', false),
        ('work/budget.xlsx', 'drive-2', true),
      ]);
    },
  );

  test('dispose ignores a late load completion without throwing', () async {
    final pending = Completer<Uint8List>();
    final controller = WorkbookViewerController(
      path: 'budget.xlsx',
      loadWorkbook: (path, {serial}) => pending.future,
      convertWorkbook: (path, {serial, overwrite = false}) async =>
          'budget.qsheet',
    );

    final loadFuture = controller.load();
    controller.dispose();
    pending.complete(sampleBytes);
    await loadFuture;
  });
}
