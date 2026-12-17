import 'package:web/web.dart' as web;

/// Whether the browser shows PDFs itself: `navigator.pdfViewerEnabled`. It is
/// false where there is no inline viewer, as on most mobile browsers, which
/// would save the file rather than show it.
bool get browserHasPdfViewer => web.window.navigator.pdfViewerEnabled;
