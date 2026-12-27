import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The app's own channel to `ComputerBackupChannel.swift` in the macOS runner:
/// folder access, the network and the battery, the window, and starting at
/// login (#5683).
const macComputerChannel = MethodChannel('org.autobutler.quark/computer');

/// Access to the folders a person chose for backup on a Mac (#5683).
///
/// The sandbox lets the app read a folder once the person picks it, until the
/// app exits. This keeps a security-scoped bookmark of each one, which opens it
/// again. They are kept by path and not by account, since they are the
/// computer's own.
class ComputerFolderAccess {
  /// Creates access over the app's channel.
  const ComputerFolderAccess();

  static const _key = 'computerBackup.folderAccess';

  static Future<Map<String, Object?>> _load() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final decoded = jsonDecode(prefs.getString(_key) ?? '{}');
      return decoded is Map<String, dynamic> ? decoded : {};
    } on FormatException {
      return {};
    }
  }

  static Future<void> _save(String path, Uint8List bookmark) async {
    final kept = {...await _load(), path: base64Encode(bookmark)};
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(kept));
  }

  /// Remembers the folder at [path], which the person just picked. Throws when
  /// macOS gives nothing to remember it by.
  Future<void> keep(String path) async => _save(
    path,
    (await macComputerChannel.invokeMethod<Uint8List>('bookmarkFolder', path))!,
  );

  /// Opens those of [paths] that can't be read yet, until the app exits. One
  /// that stays shut is found out by reading it: the system still says that it
  /// is there.
  Future<void> open(List<String> paths) async {
    Map<String, Object?>? kept;
    for (final path in paths) {
      if (await _canRead(path)) continue;
      final bookmark = (kept ??= await _load())[path];
      if (bookmark is! String) continue;
      try {
        final renewed = await macComputerChannel.invokeMethod<Uint8List>(
          'openFolder',
          {'path': path, 'bookmark': base64Decode(bookmark)},
        );
        if (renewed != null) await _save(path, renewed);
      } catch (e) {
        debugPrint('[computer_folder_access.dart] Not opened: $e');
      }
    }
  }

  static Future<bool> _canRead(String path) async {
    try {
      await Directory(path).list(followLinks: false).isEmpty;
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Every mounted drive, as `networkMounts` reads them.
  Future<String> mounts() async {
    try {
      return await macComputerChannel.invokeMethod<String>('mounts') ?? '';
    } catch (e) {
      debugPrint('[computer_folder_access.dart] No mounts: $e');
      return '';
    }
  }
}
