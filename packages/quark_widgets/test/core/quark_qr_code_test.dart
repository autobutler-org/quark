import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/core/quark_qr_code/qr_matrix.dart';

import '../support/pump.dart';
import 'quark_qr_code_fixtures.dart';

List<String> _rows(QrMatrix matrix) => [
  for (var y = 0; y < matrix.size; y++)
    [
      for (var x = 0; x < matrix.size; x++) matrix.isDark(x, y) ? '#' : '.',
    ].join(),
];

void main() {
  // The frame's encoder is read back by a real QR reader in
  // internal/server/frame/qr_test.go; matching it module for module carries
  // that proof over to this port, across versions 1, 4 and 9.
  test('draws exactly what the frame’s encoder draws', () {
    for (final MapEntry(key: text, value: grid) in qrJsGrids.entries) {
      final matrix = QrMatrix.encode(text);
      expect(matrix, isNotNull, reason: text);
      expect(_rows(matrix!), grid, reason: text);
    }
  });

  test('refuses text longer than version 10 holds', () {
    expect(QrMatrix.encode('y' * 213), isNotNull);
    expect(QrMatrix.encode('y' * 214), isNull);
  });

  testBothViewports('draws at its size, and reads as an image', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Center(
        child: QuarkQrCode(
          data: 'https://quark.local/connect?id=ABCD',
          semanticLabel: 'Code to scan',
          size: 180,
        ),
      ),
      size: size,
    );

    expect(tester.getSize(find.byType(QuarkQrCode)), const Size(180, 180));
    expect(find.bySemanticsLabel('Code to scan'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('draws nothing for text too long to fit', (tester) async {
    await pumpAt(
      tester,
      QuarkQrCode(data: 'y' * 300, semanticLabel: 'Code to scan'),
    );

    expect(
      find.descendant(
        of: find.byType(QuarkQrCode),
        matching: find.byType(CustomPaint),
      ),
      findsNothing,
    );
  });
}
