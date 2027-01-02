// cspell:words aarch64 androideabi CFLAGS GOARM mingw ndk
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../hook/build.dart';

/// The parts of the build hook that configure Android and Windows builds (#5670, #5677).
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

  test('links Android libraries with 16 KB ELF page alignment', () {
    expect(
      androidCgoEnv(
        architecture: Architecture.arm64,
        targetNdkApi: 24,
        compiler: '/sdk/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang',
      ),
      {
        'CGO_ENABLED': '1',
        'GOOS': 'android',
        'GOARCH': 'arm64',
        'CC': '/sdk/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang',
        'CGO_CFLAGS': '--target=aarch64-linux-android24 -fPIC -O2',
        'CGO_LDFLAGS':
            '--target=aarch64-linux-android24 -Wl,-z,max-page-size=16384',
      },
    );
    expect(
      androidCgoEnv(
        architecture: Architecture.x64,
        targetNdkApi: 24,
        compiler: '/sdk/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang',
      ),
      {
        'CGO_ENABLED': '1',
        'GOOS': 'android',
        'GOARCH': 'amd64',
        'CC': '/sdk/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang',
        'CGO_CFLAGS': '--target=x86_64-linux-android24 -fPIC -O2',
        'CGO_LDFLAGS':
            '--target=x86_64-linux-android24 -Wl,-z,max-page-size=16384',
      },
    );
    expect(
      androidCgoEnv(
        architecture: Architecture.arm,
        targetNdkApi: 24,
        compiler: '/sdk/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang',
      ),
      {
        'CGO_ENABLED': '1',
        'GOOS': 'android',
        'GOARCH': 'arm',
        'GOARM': '7',
        'CC': '/sdk/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang',
        'CGO_CFLAGS': '--target=armv7a-linux-androideabi24 -fPIC -O2',
        'CGO_LDFLAGS':
            '--target=armv7a-linux-androideabi24 -Wl,-z,max-page-size=16384',
      },
    );
  });

  test('says what to install when the Android NDK clang is missing', () {
    for (final compiler in [null, '']) {
      expect(
        () => androidCgoEnv(
          architecture: Architecture.arm64,
          targetNdkApi: 24,
          compiler: compiler,
        ),
        throwsA(
          isA<StateError>().having((e) => e.message, 'fix', contains('NDK')),
        ),
      );
    }
  });
}
