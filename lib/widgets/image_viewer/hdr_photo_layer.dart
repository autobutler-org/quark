/// The photo drawn by the platform's own image view, which applies an HDR
/// gain map where Flutter's engine cannot, and whether this screen can show
/// one. Web gets an `<img>`, iOS gets a native `UIImageView` platform view
/// (#4502), Android gets a native `ImageView` platform view with HDR window
/// color mode (#4503), and other builds get a stand-in that says no, so the
/// viewer keeps Flutter's SDR image (#4193).
library;

export 'package:quark/widgets/image_viewer/hdr_photo_layer_stub.dart'
    if (dart.library.io) 'package:quark/widgets/image_viewer/hdr_photo_layer_io.dart'
    if (dart.library.js_interop) 'package:quark/widgets/image_viewer/hdr_photo_layer_web.dart';
