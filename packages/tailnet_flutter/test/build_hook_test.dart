// cspell:words nologo
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../hook/build.dart';

/// The parts of the build hook that differ on a Windows build machine (#5670).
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

  test('sets up the MSVC environment before cl builds the stand-in', () {
    expect(
      msvcStubArgs(
        environmentScript: r'C:\Program Files\VS\vcvars64.bat',
        environmentArgs: const ['-foo'],
        compiler: r'C:\Program Files\VS\cl.exe',
        source: r'C:\quark\hook\stub.c',
        out: r'C:\quark\out\tsnetbridge.dll',
      ),
      [
        '/d',
        '/c',
        'call',
        r'C:\Program Files\VS\vcvars64.bat',
        '-foo',
        '>nul',
        '&&',
        r'C:\Program Files\VS\cl.exe',
        '/nologo',
        '/LD',
        r'C:\quark\hook\stub.c',
        r'/Fe:C:\quark\out\tsnetbridge.dll',
      ],
    );
  });
}
