import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:quark/models/reader_settings.dart';
import 'package:quark/utils/reader_config.dart';

/// Reads the device's current system display brightness in `[0.05, 1.0]`.
typedef GetSystemBrightnessFn = Future<double> Function();

/// Applies an app-window display brightness override in `[0.05, 1.0]`.
typedef SetHardwareBrightnessFn = Future<void> Function(double brightness);

/// Temporarily restores system display brightness while the app is inactive or
/// in the background with a reader still mounted.
typedef SuspendHardwareBrightnessFn = Future<void> Function();

/// Clears any reader brightness override and restores system display
/// brightness permanently.
typedef ResetHardwareBrightnessFn = Future<void> Function();

/// Session-scoped hardware screen brightness controller shared by the EPUB
/// reader (`BookReaderPage`) and the PDF reader (`PdfViewerPage`) (#4861,
/// #5482).
///
/// Backed on iOS by `ScreenBrightnessChannel` in `ios/Runner/AppDelegate.swift`
/// (`UIWindowScene.screen.brightness`) and on Android by
/// `ScreenBrightnessChannel.kt` (`WindowManager.LayoutParams.screenBrightness`),
/// requiring zero OS permissions on either platform. On web and desktop
/// platforms [isSupported] is false, so the Brightness row in
/// `QuarkReaderLightControl` stays hidden and all methods are safe no-ops.
///
/// Brightness starts each app session at **Match device** ([isMatchingDevice]
/// is true, [overrideBrightness] is null) so dimming a book to `5%` in bed at
/// night can never leave the phone unreadable outdoors the next afternoon.
/// Within an app session, an override chosen in an EPUB carries over when
/// opening a PDF (and vice versa), while closing the last open reader or
/// moving the app to the background always restores the system brightness
/// immediately.
class ReaderBrightnessService extends ChangeNotifier {
  /// Creates a brightness service; tests pass fake callbacks and
  /// [isSupported] to exercise lifecycle and handoff rules without platform
  /// channels.
  ReaderBrightnessService({
    bool? isSupported,
    GetSystemBrightnessFn? getSystemBrightness,
    SetHardwareBrightnessFn? setHardwareBrightness,
    SuspendHardwareBrightnessFn? suspendHardwareBrightness,
    ResetHardwareBrightnessFn? resetHardwareBrightness,
    Stream<double>? externalBrightnessChanges,
  }) : isSupported = isSupported ?? _defaultIsSupported,
       _getSystemBrightness = getSystemBrightness ?? _channelGetSystem,
       _setHardwareBrightness = setHardwareBrightness ?? _channelSetBrightness,
       _suspendHardwareBrightness =
           suspendHardwareBrightness ?? _channelSuspendBrightness,
       _resetHardwareBrightness =
           resetHardwareBrightness ?? _channelResetBrightness,
       _externalBrightnessChanges =
           externalBrightnessChanges ?? _channelExternalChanges();

  /// Shared session-scoped brightness service used across EPUB and PDF
  /// readers.
  static final ReaderBrightnessService instance = ReaderBrightnessService();

  static const MethodChannel _methodChannel = MethodChannel(
    'org.autobutler.quark/screen_brightness',
  );
  static const EventChannel _eventChannel = EventChannel(
    'org.autobutler.quark/screen_brightness/events',
  );

  static bool get _defaultIsSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  static double _clampBrightness(double value) =>
      value.clamp(ReaderConfig.minBrightness, ReaderConfig.maxBrightness);

  static Future<double> _channelGetSystem() async {
    try {
      final value = await _methodChannel.invokeMethod<num>(
        'getSystemBrightness',
      );
      if (value == null) return ReaderConfig.defaultSystemBrightnessFallback;
      return _clampBrightness(value.toDouble());
    } on MissingPluginException {
      return ReaderConfig.defaultSystemBrightnessFallback;
    } on PlatformException {
      return ReaderConfig.defaultSystemBrightnessFallback;
    }
  }

  static Future<void> _channelSetBrightness(double brightness) async {
    try {
      await _methodChannel.invokeMethod<void>('setBrightness', {
        'brightness': _clampBrightness(brightness),
      });
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  static Future<void> _channelSuspendBrightness() async {
    try {
      await _methodChannel.invokeMethod<void>('suspendBrightness');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  static Future<void> _channelResetBrightness() async {
    try {
      await _methodChannel.invokeMethod<void>('resetBrightness');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  static Stream<double> _channelExternalChanges() => _eventChannel
      .receiveBroadcastStream()
      .handleError(
        (Object _) {},
        test: (e) => e is MissingPluginException || e is PlatformException,
      )
      .expand((Object? event) {
        if (event is num && event.toDouble().isFinite) {
          return <double>[_clampBrightness(event.toDouble())];
        }
        return const <double>[];
      });

  /// Whether this platform supports app-window display brightness control
  /// (true on iOS and Android, false on web and desktop).
  final bool isSupported;

  final GetSystemBrightnessFn _getSystemBrightness;
  final SetHardwareBrightnessFn _setHardwareBrightness;
  final SuspendHardwareBrightnessFn _suspendHardwareBrightness;
  final ResetHardwareBrightnessFn _resetHardwareBrightness;
  final Stream<double> _externalBrightnessChanges;

  final Set<Object> _activeReaders = <Object>{};
  StreamSubscription<double>? _externalSub;
  bool _disposed = false;
  bool _inForeground = true;
  bool _hardwareApplied = false;

  double _deviceBrightness = ReaderConfig.defaultSystemBrightnessFallback;
  double? _overrideBrightness;

  /// Active session brightness override in `[0.05, 1.0]`, or null when
  /// matching the device's system brightness.
  double? get overrideBrightness => _overrideBrightness;

  /// Whether screen brightness currently follows the device rather than an
  /// active in-reader override.
  bool get isMatchingDevice => _overrideBrightness == null;

  /// Last observed system brightness in `[0.05, 1.0]`, used to position the
  /// slider thumb near the screen's actual brightness before an override is
  /// chosen.
  double get deviceBrightness => _deviceBrightness;

  /// Effective brightness fraction represented by the slider thumb.
  double get displayBrightness => _overrideBrightness ?? _deviceBrightness;

  /// Index in [ReaderConfig.brightnessSteps] nearest [displayBrightness].
  int get brightnessStep => ReaderSettings.nearestStep(
    ReaderConfig.brightnessSteps,
    displayBrightness,
  );

  /// Whether at least one reader page currently holds an active lease.
  bool get hasActiveReader => _activeReaders.isNotEmpty;

  /// Registers [lease] for a mounted reader page. Applies the current session
  /// override immediately when one is active, or queries the system brightness
  /// so the slider thumb starts near the screen's current level.
  void attachReader(Object lease) {
    if (!isSupported || _disposed) return;
    final added = _activeReaders.add(lease);
    if (!added) return;
    _ensureExternalSubscription();
    if (!_inForeground) return;
    final target = _overrideBrightness;
    if (target != null) {
      _hardwareApplied = true;
      unawaited(_safeSetHardware(target));
    } else {
      unawaited(_refreshSystemBrightness());
    }
  }

  /// Releases [lease] when a reader page disposes. When no other reader page
  /// remains mounted, immediately restores the system display brightness while
  /// remembering [overrideBrightness] for the next book opened in this session.
  void detachReader(Object lease) {
    if (!isSupported) return;
    final removed = _activeReaders.remove(lease);
    if (!removed || _activeReaders.isNotEmpty) return;
    unawaited(_externalSub?.cancel());
    _externalSub = null;
    if (_hardwareApplied) {
      _hardwareApplied = false;
      unawaited(_safeResetHardware());
    }
  }

  /// Sets the session brightness override to step [step] of
  /// [ReaderConfig.brightnessSteps] and applies it immediately when an active
  /// reader is in the foreground.
  void setBrightnessStep(int step) {
    if (!isSupported || _disposed) return;
    final clampedStep = step.clamp(0, ReaderConfig.brightnessSteps.length - 1);
    final next = ReaderConfig.brightnessSteps[clampedStep];
    if (_overrideBrightness == next) {
      if (_activeReaders.isNotEmpty && _inForeground && !_hardwareApplied) {
        _hardwareApplied = true;
        unawaited(_safeSetHardware(next));
      }
      return;
    }
    _overrideBrightness = next;
    if (_activeReaders.isNotEmpty && _inForeground) {
      _hardwareApplied = true;
      unawaited(_safeSetHardware(next));
    }
    _notify();
  }

  /// Clears any active brightness override back to **Match device** and
  /// restores the system display brightness immediately.
  void matchDevice() {
    if (_disposed) return;
    final hadOverride = _overrideBrightness != null;
    final hadHardware = _hardwareApplied;
    _overrideBrightness = null;
    _hardwareApplied = false;
    if (isSupported) {
      if (hadOverride || hadHardware) {
        unawaited(_safeResetHardware());
      }
      if (_activeReaders.isNotEmpty && _inForeground) {
        unawaited(_refreshSystemBrightness());
      }
    }
    if (hadOverride) _notify();
  }

  /// Restores system display brightness whenever the app leaves the foreground
  /// (`inactive`, `hidden`, `paused`, `detached`) and re-applies the active
  /// session override on `resumed` while a reader remains open.
  void onAppLifecycleStateChanged(AppLifecycleState state) {
    if (!isSupported || _disposed) return;
    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (!_inForeground) return;
        _inForeground = false;
        if (_hardwareApplied) {
          _hardwareApplied = false;
          unawaited(_safeSuspendHardware());
        }
      case AppLifecycleState.resumed:
        if (_inForeground) return;
        _inForeground = true;
        if (_activeReaders.isEmpty) return;
        final target = _overrideBrightness;
        if (target != null) {
          _hardwareApplied = true;
          unawaited(_safeSetHardware(target));
        } else {
          unawaited(_refreshSystemBrightness());
        }
    }
  }

  void _ensureExternalSubscription() {
    if (_externalSub != null) return;
    _externalSub = _externalBrightnessChanges.listen(
      _onExternalBrightnessChanged,
      onError: (Object _) {},
    );
  }

  void _onExternalBrightnessChanged(double systemBrightness) {
    if (_disposed) return;
    final clamped = _clampBrightness(systemBrightness);
    final changed =
        _overrideBrightness != null ||
        (_deviceBrightness - clamped).abs() > 1e-6;
    _deviceBrightness = clamped;
    _overrideBrightness = null;
    _hardwareApplied = false;
    if (changed) _notify();
  }

  Future<void> _refreshSystemBrightness() async {
    try {
      final current = _clampBrightness(await _getSystemBrightness());
      if (_disposed || _overrideBrightness != null) return;
      if ((_deviceBrightness - current).abs() > 1e-6) {
        _deviceBrightness = current;
        _notify();
      }
    } catch (_) {
      // Keep the fallback thumb position if the platform query fails.
    }
  }

  Future<void> _safeSetHardware(double brightness) async {
    try {
      await _setHardwareBrightness(_clampBrightness(brightness));
    } catch (_) {}
  }

  Future<void> _safeSuspendHardware() async {
    try {
      await _suspendHardwareBrightness();
    } catch (_) {}
  }

  Future<void> _safeResetHardware() async {
    try {
      await _resetHardwareBrightness();
    } catch (_) {}
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_externalSub?.cancel());
    _externalSub = null;
    _activeReaders.clear();
    if (_hardwareApplied) {
      _hardwareApplied = false;
      unawaited(_safeResetHardware());
    }
    super.dispose();
  }
}
