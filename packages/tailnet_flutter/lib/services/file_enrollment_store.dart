/// The default [EnrollmentStore]: one `tunnel.json` per host (#3784).
library;

import 'dart:convert';
import 'dart:io';

import 'package:tailnet_flutter/services/enrollment_store.dart';

/// Keeps each host's enrollment in `tunnel.json` in its [hostDir], beside the
/// node's state and readable by the owner only.
class FileEnrollmentStore implements EnrollmentStore {
  /// Creates a store under the directory [rootDir] returns.
  const FileEnrollmentStore(this._rootDir);

  final Future<Directory> Function() _rootDir;

  /// Directory where state and `tunnel.json` live for [host].
  ///
  /// Non-empty hosts live under `hosts/<base64url(host)>` so they cannot
  /// collide with legacy root-level `state/` + `tunnel.json` or with the
  /// fallback `default/` bucket used when callers omit [host].
  static Directory hostDir(Directory root, String host) {
    if (host.isEmpty) {
      return Directory('${root.path}/default');
    }
    final key = base64Url.encode(utf8.encode(host));
    return Directory('${root.path}/hosts/$key');
  }

  /// The enrollment file inside [dir].
  static File configFile(Directory dir) => File('${dir.path}/tunnel.json');

  /// The enrollment in [dir], or null when there is none or it is damaged.
  static Future<TunnelConfig?> readFrom(Directory dir) async {
    final file = configFile(dir);
    if (!await file.exists()) return null;
    try {
      final json = jsonDecode(await file.readAsString());
      return json is Map<String, dynamic> ? TunnelConfig.fromJson(json) : null;
    } on FormatException {
      return null;
    }
  }

  /// Restricts [dir] to owner-only permissions (`0700`) on POSIX hosts.
  static Future<void> restrictDirectory(Directory dir) =>
      _restrictMode(dir.path, '700');

  /// Windows has no modes: the user's profile already keeps other accounts out.
  static Future<void> _restrictMode(String path, String mode) async {
    if (!Platform.isLinux && !Platform.isMacOS) return;
    try {
      await Process.run('chmod', [mode, path]);
    } on ProcessException {
      // Best effort: hosts without chmod keep the process default.
    }
  }

  @override
  Future<TunnelConfig?> read(String host) async =>
      readFrom(hostDir(await _rootDir(), host));

  @override
  Future<void> write(String host, TunnelConfig config) async {
    final dir = hostDir(await _rootDir(), host);
    await dir.create(recursive: true);
    await restrictDirectory(dir);
    final file = configFile(dir);
    await file.writeAsString(jsonEncode(config.toJson()));
    await _restrictMode(file.path, '600');
  }

  @override
  Future<void> delete(String host) async {
    final file = configFile(hostDir(await _rootDir(), host));
    if (await file.exists()) await file.delete();
  }

  /// Deletes the whole root directory, which holds nothing else but the nodes'
  /// own state.
  @override
  Future<void> clear() async {
    final root = await _rootDir();
    if (await root.exists()) await root.delete(recursive: true);
  }
}
