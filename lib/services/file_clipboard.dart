import 'package:flutter/services.dart';

const _channel = MethodChannel('org.autobutler.quark/clipboard');

/// Puts the files at [paths] on this Linux computer's clipboard, as its file
/// manager does, so that they paste into an email or a chat as attachments
/// (`linux/runner/file_clipboard.cc`, #5873). Whether it did.
///
/// The files have to stay where they are until they are pasted.
Future<bool> copyFilesToClipboard(List<String> paths) async {
  try {
    return await _channel.invokeMethod<bool>('copyFiles', paths) ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
