// cspell:words CFLAGS mingw
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../hook/build.dart';

/// The parts of the build hook that differ on a Windows build machine (#5670, #5677).
void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('tailnet_hook_test_');
  });
  tearDown(() => root.delete(recursive: true));

  Directory dir(String name) => Directory('${root.path}/$name')..createSync();

  test('finds a tool on a colon-separated PATH', () {
    final empty = dir('empty');
    final bin = dir('bin');
    File('${bin.path}/go').createSync();

    expect(
      findOnPath('go', path: ':${empty.path}:${bin.path}', isWindows: false),
      '${bin.path}/go',
    );
    expect(findOnPath('gcc', path: bin.path, isWindows: false), isNull);
    expect(findOnPath('go', path: '', isWindows: false), isNull);
  }, skip: Platform.isWindows ? 'a drive letter holds a colon' : false);

  test('finds a .exe on a semicolon-separated Windows PATH', () {
    final empty = dir('empty');
    final bin = dir('bin');
    // Git Bash tools can sit beside a script with no extension, which Windows
    // cannot start.
    File('${empty.path}/gcc').createSync();
    File('${bin.path}/gcc.exe').createSync();

    expect(
      findOnPath('gcc', path: '${empty.path};;${bin.path}', isWindows: true),
      '${bin.path}/gcc.exe',
    );
  });

  test('builds the Windows library with the MinGW compiler', () {
    // Go splits CC on spaces, so the path is quoted.
    expect(
      windowsCgoEnv(
        architecture: Architecture.x64,
        compiler: r'C:\Program Files\mingw64\bin/gcc.exe',
      ),
      {
        'CGO_ENABLED': '1',
        'GOOS': 'windows',
        'GOARCH': 'amd64',
        'CC': r'"C:\Program Files\mingw64\bin/gcc.exe"',
        'CGO_CFLAGS': '-O2',
        'CGO_LDFLAGS': '-static',
      },
    );
  });

  test('says what to install when a Windows PC has no MinGW', () {
    expect(
      () => windowsCgoEnv(architecture: Architecture.x64, compiler: null),
      throwsA(
        isA<StateError>().having((e) => e.message, 'fix', contains('MinGW')),
      ),
    );
  });

  test('builds for Windows on x64 only', () {
    expect(
      () => windowsCgoEnv(architecture: Architecture.arm64, compiler: 'gcc'),
      throwsUnsupportedError,
    );
  });
}
