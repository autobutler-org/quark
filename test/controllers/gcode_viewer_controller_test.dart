// cspell:ignore gcode toolpath
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/code_viewer_controller.dart';
import 'package:quark/controllers/gcode_viewer_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// [layers] square layers 0.2 mm apart, 10 mm across.
Uint8List squares(int layers) {
  final gcode = StringBuffer('G90\nM82\n');
  var e = 0;
  for (var layer = 1; layer <= layers; layer++) {
    gcode
      ..writeln('G1 Z${(layer * 0.2).toStringAsFixed(1)}')
      ..writeln('G0 X0 Y0')
      ..writeln('G1 X10 Y0 E${++e}')
      ..writeln('G1 X10 Y10 E${++e}')
      ..writeln('G1 X0 Y10 E${++e}')
      ..writeln('G1 X0 Y0 E${++e}');
  }
  return Uint8List.fromList(utf8.encode(gcode.toString()));
}

/// `GcodeViewerController` (#3229): it reads the file a ranged chunk at a
/// time and never more than its caps, groups the toolpath by layer, and
/// surfaces a failed request.
void main() {
  late List<({int start, int length})> reads;

  setUp(() => reads = []);

  /// A Quark serving [bytes], saying how big the file is unless
  /// [reportsSize] is false.
  ReadCodeRangeFn quark(Uint8List bytes, {bool reportsSize = true}) =>
      (path, {required start, required length, serial}) async {
        reads.add((start: start, length: length));
        return (
          bytes: Uint8List.sublistView(
            bytes,
            start.clamp(0, bytes.length),
            (start + length).clamp(0, bytes.length),
          ),
          totalSize: reportsSize ? bytes.length : null,
        );
      };

  GcodeViewerController controller(
    ReadCodeRangeFn readRange, {
    int chunkBytes = 64,
    int sliceBytes = 16,
    int maxBytes = 1 << 20,
    QuarkGcodeLimits limits = const QuarkGcodeLimits(),
  }) {
    final controller = GcodeViewerController(
      path: 'prints/cup.gcode',
      readRange: readRange,
      chunkBytes: chunkBytes,
      sliceBytes: sliceBytes,
      maxBytes: maxBytes,
      limits: limits,
      yieldToUi: () async {},
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('reads the file in chunks and shows the top layer', () async {
    final file = squares(5);
    final viewer = controller(quark(file));
    await viewer.load();
    expect(viewer.isLoading, isFalse);
    expect(viewer.error, isNull);
    expect(viewer.toolpath!.layers, hasLength(5));
    expect(viewer.toolpath!.isTruncated, isFalse);
    expect(viewer.layer, 4);
    expect(viewer.fileSize, file.length);
    expect(viewer.progress, 1);
    // Every read is a chunk, one after the other, and none asks past it.
    expect(reads.length, (file.length / 64).ceil());
    for (var i = 0; i < reads.length; i++) {
      expect(reads[i], (start: i * 64, length: 64));
    }
  });

  test('a file whose size is not reported ends at a short read', () async {
    final file = squares(3);
    final viewer = controller(quark(file, reportsSize: false));
    await viewer.load();
    expect(viewer.toolpath!.layers, hasLength(3));
    expect(viewer.toolpath!.isTruncated, isFalse);
    expect(viewer.progress, isNull);
  });

  test('stops at the byte cap and marks the toolpath cut short', () async {
    final file = squares(40);
    final viewer = controller(quark(file), maxBytes: 512);
    await viewer.load();
    final read = reads.fold(0, (sum, r) => sum + r.length);
    expect(read, 512);
    expect(viewer.toolpath!.isTruncated, isTrue);
    expect(viewer.toolpath!.layers.length, lessThan(40));
    expect(viewer.toolpath!.layers, isNotEmpty);
    expect(viewer.progress, 1);
  });

  test('stops reading once the segment cap is reached', () async {
    final file = squares(40);
    final viewer = controller(
      quark(file),
      limits: const QuarkGcodeLimits(maxSegments: 8),
    );
    await viewer.load();
    expect(viewer.toolpath!.isTruncated, isTrue);
    expect(viewer.toolpath!.segmentCount, 8);
    expect(reads.length, lessThan((file.length / 64).ceil()));
  });

  test('a failed request sets the error, and Retry reads again', () async {
    var fail = true;
    final serve = quark(squares(2));
    final viewer = controller((
      path, {
      required start,
      required length,
      serial,
    }) async {
      if (fail) throw ApiException(500, 'boom');
      return serve(path, start: start, length: length, serial: serial);
    });
    await viewer.load();
    expect(viewer.error, isA<ApiException>());
    expect(viewer.isLoading, isFalse);
    fail = false;
    await viewer.load();
    expect(viewer.error, isNull);
    expect(viewer.toolpath!.layers, hasLength(2));
  });

  test('an empty file is an empty toolpath, not an error', () async {
    final viewer = controller(quark(Uint8List(0)));
    await viewer.load();
    expect(viewer.error, isNull);
    expect(viewer.toolpath!.isEmpty, isTrue);
  });

  test('setLayer clamps and setShowTravels toggles', () async {
    final viewer = controller(quark(squares(3)));
    await viewer.load();
    var notified = 0;
    viewer.addListener(() => notified++);
    viewer.setLayer(-5);
    expect(viewer.layer, 0);
    viewer.setLayer(99);
    expect(viewer.layer, 2);
    viewer.setLayer(2);
    viewer.setShowTravels(true);
    expect(viewer.showTravels, isTrue);
    viewer.setShowTravels(true);
    expect(notified, 3);
  });

  test('a load started again drops the one before it', () async {
    final file = squares(3);
    final serve = quark(file);
    final viewer = controller((
      path, {
      required start,
      required length,
      serial,
    }) async {
      await Future<void>.delayed(Duration.zero);
      return serve(path, start: start, length: length, serial: serial);
    });
    final first = viewer.load();
    final second = viewer.load();
    await Future.wait([first, second]);
    expect(viewer.toolpath!.layers, hasLength(3));
    expect(viewer.isLoading, isFalse);
  });
}
