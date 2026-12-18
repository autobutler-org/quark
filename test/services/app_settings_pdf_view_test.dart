import 'package:flutter/widgets.dart' show Orientation, Rect;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/pdf_margin_bounds.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
  });

  test(
    'persists PDF view settings including pageColor and trimMargins',
    () async {
      const portrait = PdfViewSettings(
        mode: PdfViewMode.onePage,
        fit: PdfPageFit.wholePage,
        pageColor: PdfPageColor.dark,
        trimMargins: true,
      );
      const landscape = PdfViewSettings(
        mode: PdfViewMode.twoPages,
        coverAlone: false,
        pageColor: PdfPageColor.sepia,
        trimMargins: false,
      );

      await AppSettings.instance.setPdfViewSettings(
        Orientation.portrait,
        portrait,
      );
      await AppSettings.instance.setPdfViewSettings(
        Orientation.landscape,
        landscape,
      );

      expect(
        AppSettings.instance.pdfViewSettings(Orientation.portrait),
        portrait,
      );
      expect(
        AppSettings.instance.pdfViewSettings(Orientation.landscape),
        landscape,
      );
    },
  );

  test(
    'persists per-book PDF margin bounds keyed by path and serial',
    () async {
      const bounds = PdfMarginBounds(
        odd: Rect.fromLTRB(0.18, 0.12, 0.88, 0.88),
        even: Rect.fromLTRB(0.12, 0.12, 0.82, 0.88),
        medianAspect: 0.7727,
        outliers: {1, 9},
      );

      expect(AppSettings.instance.pdfMarginBounds('books/novel.pdf'), isNull);

      await AppSettings.instance.setPdfMarginBounds(
        'books/novel.pdf',
        bounds,
        serial: 'drive-a',
      );

      expect(
        AppSettings.instance.pdfMarginBounds(
          'books/novel.pdf',
          serial: 'drive-a',
        ),
        bounds,
      );
      expect(
        AppSettings.instance.pdfMarginBounds(
          'books/novel.pdf',
          serial: 'drive-b',
        ),
        isNull,
      );
    },
  );
}
