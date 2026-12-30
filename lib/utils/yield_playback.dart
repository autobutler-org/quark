import 'package:flutter/foundation.dart';

/// Calls [pause] whenever [source] starts playing, which [isPlaying] reads: how
/// one of the app's players gives way to another. Only a start counts, so what
/// was paused can be played again while [source] goes on.
///
/// Returns what stops listening, for a player that goes before [source] does.
VoidCallback yieldPlayback(
  Listenable source,
  bool Function() isPlaying,
  VoidCallback pause,
) {
  var was = isPlaying();
  void listener() {
    final now = isPlaying();
    final started = now && !was;
    was = now;
    if (started) pause();
  }

  source.addListener(listener);
  return () => source.removeListener(listener);
}
