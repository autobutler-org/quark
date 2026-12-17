import 'package:quark/services/media_kit_music_engine.dart';
import 'package:quark/services/music_engine.dart';

/// A native build's [MusicEngine]: libmpv through `media_kit`.
MusicEngine createMusicEngine() => MediaKitMusicEngine();
