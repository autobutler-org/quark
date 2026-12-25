import 'package:quark/services/kiosk_speaker.dart';

/// A browser is never a display kiosk: it never guards playback.
KioskSpeaker createKioskSpeaker() => UnguardedSpeaker();
