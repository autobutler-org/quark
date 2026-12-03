import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/utils/emulator_loopback.dart';

/// What woke the app to back up in the background (#4164).
enum PhoneBackupWake {
  /// A long background task, which iOS starts when the phone is idle, and
  /// only on power when Only while charging is on.
  processing,

  /// A short app refresh, about 30 seconds, for the newest photos.
  refresh,
}

/// One file the phone's background uploader has finished with, whatever
/// the Quark answered.
class PhoneBackupHandOffResult {
  /// Creates a result.
  const PhoneBackupHandOffResult({
    required this.id,
    required this.tag,
    required this.statusCode,
    required this.body,
  });

  /// The id the file was handed off under: its upload session record's key.
  final String id;

  /// What the caller handed off with the file, returned as it was.
  final Map<String, dynamic> tag;

  /// The Quark's status code, 0 when the request got no answer.
  final int statusCode;

  /// The Quark's response body, empty when there was none.
  final String body;
}

/// The phone's background work, as phone backup uses it (#4164): the
/// triggers that wake a run while the app is closed, and the uploader that
/// keeps sending a large file after the app is suspended.
///
/// iOS only. Everywhere else [isAvailable] is false and nothing wakes.
abstract class PhoneBackupBackground {
  /// Whether this phone runs backup in the background at all.
  bool get isAvailable;

  /// Answers each wake with [onWake], which completes with whether the run
  /// got through, and asks the run to wrap up with [onStop] when the phone
  /// takes the time back. Says the app is ready for wakes.
  void listen({
    required Future<bool> Function(PhoneBackupWake wake) onWake,
    required VoidCallback onStop,
  });

  /// Asks the phone for the next wakes, or cancels them when [enabled] is
  /// false. [chargingOnly] makes the long task wait for power.
  Future<void> schedule({required bool enabled, required bool chargingOnly});

  /// Gives the background uploader the bytes of the file at [path] from
  /// [offset] to [total], for upload session [sessionId]. Answers false when
  /// it was not taken and the app has to send the file itself.
  ///
  /// [id] names the file in [takeHandOffs], and [tag] comes back with it.
  /// [wifiOnly] keeps the upload off mobile data.
  Future<bool> handOff({
    required String id,
    required String sessionId,
    required String path,
    required int offset,
    required int total,
    required bool wifiOnly,
    required Map<String, dynamic> tag,
  });

  /// The files still with the background uploader, by id, and those it has
  /// finished with since the last call, which it then forgets.
  Future<({Set<String> inFlight, List<PhoneBackupHandOffResult> finished})>
  takeHandOffs();
}

/// [PhoneBackupBackground] over the `org.autobutler.quark/phone_backup`
/// channel, which `PhoneBackupBackground.swift` answers.
class PhoneBackupBackgroundChannel implements PhoneBackupBackground {
  /// Creates the bridge over [channel].
  const PhoneBackupBackgroundChannel([
    this._channel = const MethodChannel('org.autobutler.quark/phone_backup'),
  ]);

  final MethodChannel _channel;

  @override
  bool get isAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void listen({
    required Future<bool> Function(PhoneBackupWake wake) onWake,
    required VoidCallback onStop,
  }) {
    if (!isAvailable) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'wake':
          final wake = PhoneBackupWake.values
              .where((wake) => wake.name == call.arguments)
              .firstOrNull;
          return wake == null ? false : onWake(wake);
        case 'stop':
          onStop();
          return null;
      }
      throw MissingPluginException(call.method);
    });
    unawaited(_invoke<void>('ready'));
  }

  @override
  Future<void> schedule({
    required bool enabled,
    required bool chargingOnly,
  }) async {
    if (!isAvailable) return;
    await _invoke<void>('schedule', {
      'enabled': enabled,
      'chargingOnly': chargingOnly,
    });
  }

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
    if (!isAvailable) return false;
    final request = ResumableUploadService.instance.chunkRequest(
      sessionId: sessionId,
      start: offset,
      end: total,
      totalSize: total,
    );
    // Remote access runs through a proxy inside the app, which is gone once
    // the app is suspended.
    if (isLoopbackHost(request.uri.host)) return false;
    return await _invoke<bool>('handOff', {
          'id': id,
          'url': request.uri.toString(),
          'headers': request.headers,
          'path': path,
          'offset': offset,
          'wifiOnly': wifiOnly,
          // The uploader accepts a certificate that fails verification only
          // when it is the one this Quark is pinned to.
          'pin': AppSettings.instance.pinnedCertificateFor(
            request.uri.toString(),
          ),
          'tag': jsonEncode(tag),
        }) ??
        false;
  }

  @override
  Future<({Set<String> inFlight, List<PhoneBackupHandOffResult> finished})>
  takeHandOffs() async {
    final answer = isAvailable
        ? await _invoke<Map<Object?, Object?>>('takeHandOffs')
        : null;
    final inFlight = answer?['inFlight'];
    final finished = answer?['finished'];
    return (
      inFlight: {
        if (inFlight is List)
          for (final id in inFlight)
            if (id is String) id,
      },
      finished: [
        if (finished is List)
          for (final item in finished) ?_result(item),
      ],
    );
  }

  static PhoneBackupHandOffResult? _result(Object? item) {
    if (item is! Map) return null;
    final id = item['id'];
    final status = item['status'];
    final body = item['body'];
    Object? tag;
    try {
      tag = jsonDecode(item['tag'] is String ? item['tag'] as String : '');
    } on FormatException {
      return null;
    }
    if (id is! String || tag is! Map<String, dynamic>) return null;
    return PhoneBackupHandOffResult(
      id: id,
      tag: tag,
      statusCode: status is int ? status : 0,
      body: body is String ? body : '',
    );
  }

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (e) {
      debugPrint('[phone_backup_background.dart] $method failed: $e');
    } on MissingPluginException {
      // A build without the native side: nothing runs in the background.
    }
    return null;
  }
}
