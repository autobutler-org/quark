import 'dart:io';

import 'package:quark/services/computer_background.dart';
import 'package:quark/services/computer_folder_access.dart';

/// Keeps Quark running on a Mac with its window closed (#5683): a login item
/// made with `SMAppService`, and the runner's window.
///
/// It shows no notice. The Dock icon says that Quark is running, brings the
/// window back when it is clicked, and has Quit in its menu. macOS runs one
/// Quark at a time, so there is never another to make room for.
class MacComputerBackground extends ComputerBackground {
  /// Creates one for the macOS [version], this Mac's unless a test passes its
  /// own.
  MacComputerBackground({String? version})
    : _version = version ?? Platform.operatingSystemVersion;

  final String _version;

  /// From macOS 13 on, which brought `SMAppService`.
  @override
  bool get isSupported {
    final major = RegExp(r'\d+').firstMatch(_version)?[0];
    return major != null && int.parse(major) >= 13;
  }

  @override
  Future<void> setStartsAtLogin(bool starts) =>
      macComputerChannel.invokeMethod<void>('setStartsAtLogin', starts);

  @override
  Future<bool> hideWindow() async =>
      await macComputerChannel.invokeMethod<bool>('hideWindow') ?? false;

  @override
  Future<void> showWindow() =>
      macComputerChannel.invokeMethod<void>('showWindow');
}
