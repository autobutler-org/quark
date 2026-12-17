/// Whether the browser this app runs in shows PDFs itself, so the PDF reader
/// can offer "Open in the browser's viewer" (#4902). The web build asks the
/// browser; every other build says no.
library;

export 'package:quark/utils/browser_pdf_viewer_stub.dart'
    if (dart.library.js_interop) 'package:quark/utils/browser_pdf_viewer_web.dart';
