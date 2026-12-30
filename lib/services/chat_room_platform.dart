/// What a voice room's encryption needs to know about where it runs (#5940):
/// the plugin behaves differently in a browser than in the apps.
library;

export 'package:quark/services/chat_room_platform_io.dart'
    if (dart.library.js_interop) 'package:quark/services/chat_room_platform_web.dart';
