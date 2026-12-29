import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:quark/utils/browser_sending.dart';
import 'package:quark/utils/web_download_web.dart';
import 'package:web/web.dart' as web;

/// Web: asks `navigator`.
BrowserSending? get browserSending => const _WebSending();

class _WebSending implements BrowserSending {
  const _WebSending();

  @override
  bool get canShareFiles {
    final navigator = web.window.navigator;
    // Both are missing on plain HTTP, and in Firefox on a computer.
    if (!navigator.has('share') || !navigator.has('canShare')) return false;
    final sample = web.File(
      ['a'.toJS].toJS,
      'a.txt',
      web.FilePropertyBag(type: 'text/plain'),
    );
    return navigator.canShare(web.ShareData(files: [sample].toJS));
  }

  @override
  bool get tapIsFresh {
    final navigator = web.window.navigator;
    // An older browser does not say, so the share itself has to find out.
    return !navigator.has('userActivation') ||
        navigator.userActivation.isActive;
  }

  @override
  Future<void> save(String url, String name) =>
      saveUrlForDownload(Uri.parse(url), name);
}
