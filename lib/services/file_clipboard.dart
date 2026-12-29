import 'package:flutter/services.dart';

const _channel = MethodChannel('org.autobutler.quark/clipboard');

/// Puts the file at [path] on this Linux computer's clipboard, as its file
/// manager does, so that it pastes into an email or a chat as an attachment
/// (`linux/runner/file_clipboard.cc`, #5873). Whether it did.
///
/// The file has to stay where it is until it is pasted.
Future<bool> copyFileToClipboard(String path) async {
  try {
    return await _channel.invokeMethod<bool>('copyFile', path) ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
