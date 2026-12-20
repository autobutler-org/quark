import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/identity_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Connect a device in Settings' Network section (#3217): the Quark's home
/// address, its ID and the pairing link a QR code shows.
///
/// Renaming the Quark moves its address, so a `hostname_changed` event, or a
/// `resync` after events were missed, reads it again. A Quark too old to have
/// the endpoint answers 404, which [isAvailable] reports so the section can
/// stay out of the way rather than show an error.
///
/// Service calls arrive as function parameters defaulting to the real ones,
/// so a test passes fakes without a mocking library.
class ConnectDeviceController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real [IdentityService] and
  /// [EventsService] unless overridden.
  ConnectDeviceController({
    Future<QuarkConnectInfo> Function() getConnectInfo =
        IdentityService.getConnectInfo,
    Stream<FileEvent>? events,
  }) : _getConnectInfo = getConnectInfo {
    _events = (events ?? EventsService.instance.events).listen(_onEvent);
  }

  final Future<QuarkConnectInfo> Function() _getConnectInfo;
  late final StreamSubscription<FileEvent> _events;

  QuarkConnectInfo? _info;
  bool _isLoading = false;
  bool _isAvailable = true;
  Object? _error;

  /// What the Quark said, or null before the first answer.
  QuarkConnectInfo? get info => _info;

  /// Whether a read is in flight.
  bool get isLoading => _isLoading;

  /// False once the Quark answered 404: it is too old to say.
  bool get isAvailable => _isAvailable;

  /// Why the last read failed, or null. The page words it with
  /// `Errors.message`.
  Object? get error => _error;

  /// Reads the info. A failure keeps what was read before.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _info = await _getConnectInfo();
      _isAvailable = true;
    } on ApiException catch (error) {
      if (error.statusCode == 404) {
        _isAvailable = false;
      } else {
        _error = error;
      }
    } catch (error) {
      _error = error;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void _onEvent(FileEvent event) {
    if (event.kind == 'hostname_changed' || event.kind == 'resync') {
      unawaited(load());
    }
  }

  @override
  void dispose() {
    unawaited(_events.cancel());
    super.dispose();
  }
}
