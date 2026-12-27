import 'package:dbus/dbus.dart';

/// A client whose bus refuses to be pinged, as dbus-broker does on Arch and
/// Fedora.
class BrokerClient extends DBusClient {
  /// Creates a client for the bus at [address].
  BrokerClient(super.address);

  @override
  Future<void> ping([String destination = 'org.freedesktop.DBus']) async =>
      throw DBusAccessDeniedException(
        DBusMethodErrorResponse(
          'org.freedesktop.DBus.Error.AccessDenied',
          const [DBusString('Sender is not authorized to send message')],
        ),
      );
}
