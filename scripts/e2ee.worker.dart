// The entry point `make generate/frontend/e2ee-worker` compiles into
// web/e2ee.worker.dart.js, the script that encrypts voice rooms' sound in a
// browser (#5940).
//
// It is dart_webrtc's own worker, at the version pubspec.lock resolves, which
// is the version of the plugin code that talks to it. livekit_client carries a
// worker too, but as of 2.16.0 that one ignores `keyDerivationAlgorithm`: it
// always derives with PBKDF2, so it could not read the apps, which use HKDF.
// ignore_for_file: implementation_imports
export 'package:dart_webrtc/src/e2ee.worker/e2ee.worker.dart';
