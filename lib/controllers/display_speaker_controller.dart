import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/bluetooth_status.dart';
import 'package:quark/services/bluetooth_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State and actions for Settings > Maintenance > Display speaker (#5466),
/// where an admin pairs the Bluetooth speaker a display kiosk plays music
/// through.
///
/// Find speakers asks the Quark for a 30-second scan and reads the status
/// every [pollInterval] until the scan ends. Pairing a speaker plays the
/// 1-second chime on it and asks whether it was heard, so a neighbor's
/// speaker paired by mistake is forgotten at once. Every failure reads
/// through [Errors.bluetooth].
///
/// Every service call is a function parameter defaulting to
/// [BluetoothService], so tests pass fakes.
class DisplaySpeakerController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller wired to [BluetoothService] unless overridden.
  DisplaySpeakerController({
    Future<BluetoothStatus> Function() getStatus = BluetoothService.status,
    Future<void> Function() scan = BluetoothService.scan,
    Future<void> Function(String address) pair = BluetoothService.pair,
    Future<void> Function() chime = BluetoothService.chime,
    Future<void> Function(String address) forget = BluetoothService.forget,
    this.pollInterval = const Duration(seconds: 2),
  }) : _getStatus = getStatus,
       _scan = scan,
       _pair = pair,
       _chime = chime,
       _forget = forget;

  final Future<BluetoothStatus> Function() _getStatus;
  final Future<void> Function() _scan;
  final Future<void> Function(String address) _pair;
  final Future<void> Function() _chime;
  final Future<void> Function(String address) _forget;

  /// How often the status is read while a scan runs.
  final Duration pollInterval;

  BluetoothStatus? _status;
  Timer? _poll;
  bool _starting = false;

  /// The last status read, or null before the first.
  BluetoothStatus? get status => _status;

  /// Why the status could not be read, or null.
  String? loadError;

  /// Why a scan or a pairing failed, or null.
  String? scanError;

  /// Why test sound or forget failed on the paired speaker, or null.
  String? speakerError;

  /// Why keeping, forgetting or replaying failed on the chime question.
  String? chimeError;

  /// Whether a scan has been asked for since the screen opened.
  bool hasScanned = false;

  /// The id of the speaker being paired, or null.
  String? pairingId;

  /// The speaker just paired whose chime is being asked about, or null.
  BluetoothSpeakerItem? chimeSpeaker;

  /// Whether test sound, forget, or a chime answer is running.
  bool isBusy = false;

  /// Whether this Quark can manage Bluetooth speakers.
  bool get isAvailable => _status?.available ?? false;

  /// Whether a scan is running.
  bool get isScanning => _starting || _poll != null;

  /// The paired speaker, the connected one first, or null.
  BluetoothSpeakerItem? get pairedSpeaker {
    final paired = _items.where((s) => _byId[s.id]!.paired).toList()
      ..sort((a, b) => (b.connected ? 1 : 0) - (a.connected ? 1 : 0));
    return paired.firstOrNull;
  }

  /// The speakers a scan found that are not paired.
  List<BluetoothSpeakerItem> get foundSpeakers =>
      _items.where((s) => !_byId[s.id]!.paired).toList();

  Map<String, BluetoothDevice> get _byId => {
    for (final d in _status?.devices ?? const <BluetoothDevice>[]) d.address: d,
  };

  /// Every speaker, named so two sharing a name are told apart by the last
  /// four characters of their address, and only then.
  List<BluetoothSpeakerItem> get _items {
    final devices = _status?.devices ?? const <BluetoothDevice>[];
    final counts = <String, int>{};
    for (final d in devices) {
      counts[d.name] = (counts[d.name] ?? 0) + 1;
    }
    return [
      for (final d in devices)
        BluetoothSpeakerItem(
          id: d.address,
          name: counts[d.name]! > 1
              ? '${d.name} (${_suffix(d.address)})'
              : d.name,
          connected: d.connected,
          battery: d.battery,
        ),
    ];
  }

  static String _suffix(String address) {
    final hex = address.replaceAll(':', '');
    return hex.length <= 4 ? hex : hex.substring(hex.length - 4);
  }

  /// Reads the status. Ends polling once the scan has ended.
  Future<void> load() async {
    try {
      _status = await _getStatus();
      loadError = null;
      if (!_status!.scanning) _stopPolling();
    } catch (e) {
      loadError = Errors.bluetooth(e, 'load the display speaker');
      _stopPolling();
    }
    notifyListeners();
  }

  /// Starts a scan, then reads the status every [pollInterval] until it ends.
  Future<void> findSpeakers() async {
    scanError = null;
    hasScanned = true;
    _starting = true;
    notifyListeners();
    try {
      await _scan();
    } catch (e) {
      _starting = false;
      scanError = Errors.bluetooth(e, 'find speakers');
      notifyListeners();
      return;
    }
    _starting = false;
    if (isDisposed) return;
    _poll?.cancel();
    _poll = Timer.periodic(pollInterval, (_) => load());
    notifyListeners();
  }

  /// Pairs [speaker], plays the chime on it, and asks about the chime.
  Future<void> pair(BluetoothSpeakerItem speaker) async {
    pairingId = speaker.id;
    scanError = null;
    notifyListeners();
    try {
      await _pair(speaker.id);
    } catch (e) {
      scanError = Errors.bluetooth(e, 'pair the speaker');
      pairingId = null;
      await load();
      return;
    }
    pairingId = null;
    chimeSpeaker = speaker;
    chimeError = null;
    notifyListeners();
    await _act(_chime, 'play the chime', (m) => chimeError = m);
    await load();
  }

  /// Plays the chime again on the speaker being asked about.
  Future<void> playChimeAgain() =>
      _act(_chime, 'play the chime', (m) => chimeError = m);

  /// The chime was heard: keep the speaker.
  Future<void> keep() async {
    chimeSpeaker = null;
    chimeError = null;
    await load();
  }

  /// The chime was not heard: forget the speaker just paired.
  Future<void> notMine() async {
    final speaker = chimeSpeaker;
    if (speaker == null) return;
    if (await _act(
      () => _forget(speaker.id),
      'forget the speaker',
      (m) => chimeError = m,
    )) {
      chimeSpeaker = null;
    }
    await load();
  }

  /// Plays the chime on the paired speaker.
  Future<void> testSound() async {
    speakerError = null;
    await _act(_chime, 'play the test sound', (m) => speakerError = m);
  }

  /// Forgets the paired speaker.
  Future<void> forgetPaired() async {
    final speaker = pairedSpeaker;
    if (speaker == null) return;
    speakerError = null;
    await _act(
      () => _forget(speaker.id),
      'forget the speaker',
      (m) => speakerError = m,
    );
    await load();
  }

  /// Runs [action] as busy; on failure hands its sentence to [onError].
  /// True when it succeeded.
  Future<bool> _act(
    Future<void> Function() action,
    String verb,
    void Function(String message) onError,
  ) async {
    isBusy = true;
    notifyListeners();
    var ok = true;
    try {
      await action();
    } catch (e) {
      onError(Errors.bluetooth(e, verb));
      ok = false;
    }
    isBusy = false;
    notifyListeners();
    return ok;
  }

  void _stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  @override
  void dispose() {
    _stopPolling();
    super.dispose();
  }
}
