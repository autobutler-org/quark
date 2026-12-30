// The entry point `make generate/frontend/e2ee-worker` compiles into
// web/e2ee.worker.dart.js, the script that encrypts voice rooms' sound in a
// browser (#5940).
//
// It is dart_webrtc's own worker, at the version pubspec.lock resolves, which
// is the version of the plugin code that talks to it. livekit_client carries a
// worker too, but as of 2.16.0 that one ignores `keyDerivationAlgorithm`: it
// always derives with PBKDF2, so it could not read the apps, which use HKDF.
// cspell:ignore rtctransform
// ignore_for_file: implementation_imports
import 'dart:js_interop';

import 'package:dart_webrtc/src/e2ee.worker/e2ee.worker.dart' as plugin;
import 'package:web/web.dart' as web;

/// Every stream's transformer, held for as long as the page is open.
///
/// Chrome connects a transformer to its stream in a second step, once the page
/// has answered, and neither it nor the plugin holds on to it until then. If
/// memory was freed in between, the stream never got a frame and was silent
/// for good (#5845).
final _held = <web.RTCRtpScriptTransformer>[];

void main() {
  plugin.self.addEventListener(
    'rtctransform',
    ((web.RTCTransformEvent event) => _held.add(event.transformer)).toJS,
  );
  plugin.main();
}
