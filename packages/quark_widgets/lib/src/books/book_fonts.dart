import 'package:flutter/services.dart';

import '../models/book_font.dart';

/// Loads the bundled [BookFont]s on first use (#4854), so the web app does
/// not download them at startup.
///
/// [load] registers a font's faces under its [BookFont.fontFamily]. Each
/// file loads once however often it is asked for; one that fails is tried
/// again next time. Text drawn in the family before it loads falls back to
/// another font and lays out again once it arrives.
///
/// ```dart
/// await BookFonts.load(BookFont.openDyslexic);
/// ```
abstract final class BookFonts {
  static final _loads = <String, Future<void>>{};

  /// Loads [font]'s faces: all of them, or only the upright regular when
  /// [regularOnly], enough to draw the font's name in a picker.
  static Future<void> load(BookFont font, {bool regularOnly = false}) =>
      Future.wait([
        for (final file in regularOnly ? font.files.take(1) : font.files)
          _loads[file] ??= _loadFile(font.fontFamily, file),
      ]);

  static Future<void> _loadFile(String family, String file) async {
    try {
      await (FontLoader(
        family,
      )..addFont(rootBundle.load('packages/quark_widgets/fonts/$file'))).load();
    } catch (_) {
      _loads.remove(file);
      rethrow;
    }
  }
}
