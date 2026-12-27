// cspell:words Donenfeld GOROOT licen
import 'dart:convert';
import 'dart:io';

/// Writes `NOTICE`: the license of every Go module `go.mod` requires, and of
/// Go itself. Run it with `make generate/notice` after changing `go.mod`.
///
/// It lists every required module rather than the ones each target links, so
/// one file covers Android, iOS, Linux, macOS, and Windows.
Future<void> main() async {
  final required = RegExp(r'^(?:require |\t)(\S+) v', multiLine: true)
      .allMatches(File('go.mod').readAsStringSync())
      .map((match) => match[1]!)
      .toSet();
  final modules = <String, String>{
    'Go standard library and runtime': (await _go([
      'env',
      'GOROOT',
    ])).trim().replaceFirst(RegExp(r'/$'), ''),
  };
  // `go mod download` prints one JSON object after another.
  final downloaded = (await _go([
    'mod',
    'download',
    '-json',
  ])).trim().replaceAll(RegExp(r'^\}\n\{', multiLine: true), '},\n{');
  for (final module in jsonDecode('[$downloaded]') as List) {
    if (module case {
      'Path': final String path,
      'Dir': final String dir,
    } when required.contains(path)) {
      modules[path] = dir;
    }
  }

  final namesByText = <String, List<String>>{};
  final licenseName = RegExp(
    r'^(licen[sc]e|copying|notice|patents)(\.(md|txt))?$',
    caseSensitive: false,
  );
  for (final MapEntry(key: name, value: dir) in modules.entries) {
    final files = [
      for (final entry in Directory(dir).listSync())
        if (entry is File && licenseName.hasMatch(entry.uri.pathSegments.last))
          entry,
    ]..sort((a, b) => a.path.compareTo(b.path));
    if (files.isEmpty) throw StateError('$name ships no license file.');
    final text = files
        .map((file) => LineSplitter.split(file.readAsStringSync()))
        .map((lines) => lines.map((line) => line.trimRight()).join('\n').trim())
        .join('\n\n');
    namesByText.putIfAbsent(text, () => []).add(name);
  }
  final missing = required.difference(modules.keys.toSet());
  if (missing.isNotEmpty) throw StateError('Not downloaded: $missing');

  final rule = '-' * 78;
  final out = StringBuffer('''
tailnet_flutter
Copyright (c) 2026 Autobutler LLC

This package is independent. It is not affiliated with, endorsed by, or
sponsored by Tailscale Inc. "Tailscale" is a trademark of Tailscale Inc., and
"WireGuard" is a registered trademark of Jason A. Donenfeld.

The native library this package builds links the third-party software below. An
app that ships the library has to reproduce these notices. This file is written
by tool/generate_notice.dart.
''');
  for (final MapEntry(key: text, value: names) in namesByText.entries) {
    out
      ..writeln('\n$rule\n')
      ..writeln([for (final name in names..sort()) '- $name'].join('\n'))
      ..writeln('\n$text');
  }
  File('NOTICE').writeAsStringSync('$out');
}

Future<String> _go(List<String> args) async {
  final result = await Process.run('go', args);
  if (result.exitCode != 0) {
    throw StateError(
      'go ${args.join(' ')} failed. Is Go installed?\n'
      '${result.stderr}',
    );
  }
  return result.stdout as String;
}
