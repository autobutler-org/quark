import 'package:flutter/foundation.dart';
import 'package:quark/services/phone_backup_background.dart';

/// In-memory fake [PhoneBackupBackground] that records scheduling, progress,
/// notification, and hand-off calls and lets tests fire wakes or complete
/// handed-off uploads.
class FakePhoneBackupBackground implements PhoneBackupBackground {
  /// Creates an available background fake by default.
  FakePhoneBackupBackground({
    this.isAvailable = true,
    this.canHandOff = true,
    this.accept = true,
  });

  /// Creates a background fake representing a platform without background work.
  FakePhoneBackupBackground.unavailable()
    : isAvailable = false,
      canHandOff = false,
      accept = false;

  Future<bool> Function(PhoneBackupWake wake)? _onWake;
  VoidCallback? _onStop;

  /// Calls to [schedule], in order.
  final List<({bool enabled, bool chargingOnly, bool wifiOnly})> schedules = [];

  /// Calls to [progress], in order.
  final List<({String title, String text, bool foreground})> reports = [];

  /// Number of calls to [requestNotifications].
  int notificationRequests = 0;

  /// Accepted calls to [handOff], in order.
  final List<
    ({
      String id,
      String path,
      int offset,
      int total,
      bool wifiOnly,
      Map<String, dynamic> tag,
    })
  >
  handedOff = [];

  final Set<String> _inFlight = {};
  final List<PhoneBackupHandOffResult> _finished = [];

  /// Whether [handOff] accepts uploads.
  bool accept;

  /// Whether [listen] has been called.
  bool get listening => _onWake != null;

  /// Fires a wake callback as the OS would.
  Future<bool> wake(PhoneBackupWake wake) => _onWake!(wake);

  /// Fires the stop callback as the OS would.
  void stop() => _onStop!();

  /// Marks handed-off upload [id] finished with [status] and [body].
  void finish(String id, int status, String body) {
    _inFlight.remove(id);
    final tag = handedOff.lastWhere((h) => h.id == id).tag;
    _finished.add(
      PhoneBackupHandOffResult(
        id: id,
        tag: tag,
        statusCode: status,
        body: body,
      ),
    );
  }

  @override
  bool isAvailable;

  @override
  bool canHandOff;

  @override
  void listen({
    required Future<bool> Function(PhoneBackupWake wake) onWake,
    required VoidCallback onStop,
  }) {
    _onWake = onWake;
    _onStop = onStop;
  }

  @override
  Future<void> schedule({
    required bool enabled,
    required bool chargingOnly,
    required bool wifiOnly,
  }) async => schedules.add((
    enabled: enabled,
    chargingOnly: chargingOnly,
    wifiOnly: wifiOnly,
  ));

  @override
  Future<void> progress({
    required String title,
    required String text,
    required bool foreground,
  }) async => reports.add((title: title, text: text, foreground: foreground));

  @override
  Future<void> requestNotifications() async => notificationRequests++;

  @override
  Future<bool> handOff({
    required String id,
    required String sessionId,
    required String path,
    required int offset,
    required int total,
    required bool wifiOnly,
    required Map<String, dynamic> tag,
  }) async {
    if (!accept) return false;
    handedOff.add((
      id: id,
      path: path,
      offset: offset,
      total: total,
      wifiOnly: wifiOnly,
      tag: tag,
    ));
    _inFlight.add(id);
    return true;
  }

  @override
  Future<({Set<String> inFlight, List<PhoneBackupHandOffResult> finished})>
  takeHandOffs() async {
    final finished = [..._finished];
    _finished.clear();
    return (inFlight: {..._inFlight}, finished: finished);
  }
}
