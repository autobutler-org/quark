import 'package:material_ui/material_ui.dart';

import 'quark_qr_code/qr_matrix.dart';

/// A QR code for [data], such as a link a phone's camera opens (#3217).
///
/// It draws the same code the photo frame draws for its sign-in (#3435):
/// byte mode, error correction level M, up to 213 bytes. Text longer than
/// that draws nothing. The code is always dark on white inside the four-module
/// light border the standard asks for, whatever the theme: cameras read
/// light-on-dark codes badly, so these colors are part of the code, not the
/// look, and do not come from the theme tokens. [semanticLabel] is what a
/// screen reader says instead.
///
/// Key prefixes: none of its own; the caller's key lands on the code.
///
/// ```dart
/// QuarkQrCode(
///   data: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
///   semanticLabel: 'Code to scan with a phone',
/// );
/// ```
class QuarkQrCode extends StatelessWidget {
  /// Creates a QR code for [data], [size] logical pixels square.
  const QuarkQrCode({
    required this.data,
    required this.semanticLabel,
    this.size = 200,
    super.key,
  });

  /// The text the code holds, at most 213 bytes of UTF-8.
  final String data;

  /// What a screen reader says for the code.
  final String semanticLabel;

  /// The width and height, border included.
  final double size;

  @override
  Widget build(BuildContext context) {
    final matrix = QrMatrix.encode(data);
    return Semantics(
      label: semanticLabel,
      image: true,
      child: SizedBox.square(
        dimension: size,
        child: matrix == null ? null : CustomPaint(painter: _QrPainter(matrix)),
      ),
    );
  }
}

/// Paints [matrix] dark on white, inside a four-module light border.
class _QrPainter extends CustomPainter {
  _QrPainter(this.matrix);

  final QrMatrix matrix;

  // The standard's quiet zone, in modules on each side.
  static const _quiet = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final modules = matrix.size + _quiet * 2;
    final module = size.shortestSide / modules;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final path = Path();
    for (var y = 0; y < matrix.size; y++) {
      for (var x = 0; x < matrix.size; x++) {
        if (matrix.isDark(x, y)) {
          path.addRect(
            Rect.fromLTWH(
              (x + _quiet) * module,
              (y + _quiet) * module,
              module,
              module,
            ),
          );
        }
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.black
        ..isAntiAlias = false,
    );
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) => oldDelegate.matrix != matrix;
}
