// cspell:words aarch64 androideabi buildmode cgo CFLAGS dylib dynamiclib ffi GOARM headerpad iphoneos iphonesimulator isysroot ldflags lresolv macosx mios mmacosx miphoneos ndk nologo rpath SDKROOT sysroot trimpath tsnetbridge

/// Compiles the embedded tailnet library the iOS, Android, Linux, and macOS app
/// loads (#1881, #4097, #5676).
///
/// Android, Linux, and macOS build a Go c-shared library. iOS is a Go c-archive
/// relinked into a dynamic library, which is what Flutter bundles. Every other
/// target gets [stub.c] so a Windows build can link without pulling in the
/// tailnet (#2877). There the stub is built with the MSVC compiler Flutter
/// hands the hook (#5670).
library;

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

const _name = 'tsnetbridge';
const _asset = 'services/embedded_tunnel_io.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final out = input.outputDirectory.resolve(
      code.targetOS.dylibFileName(_name),
    );
    await Directory.fromUri(input.outputDirectory).create(recursive: true);

    if (code.targetOS == OS.android ||
        code.targetOS == OS.iOS ||
        code.targetOS == OS.linux ||
        code.targetOS == OS.macOS) {
      await _buildGo(input, code, out);
    } else {
      await _buildStub(input, code, out);
    }
    if (!File.fromUri(out).existsSync()) {
      throw StateError('The tailnet library was not written to $out.');
    }

    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: _asset,
        linkMode: DynamicLoadingBundled(),
        file: out,
      ),
    );
    for (final relative in const [
      'cmd/tsnetbridge/bridge.go',
      'cmd/tsnetbridge/diag.go',
      'cmd/tsnetbridge/export.go',
      'cmd/tsnetbridge/main.go',
      'cmd/tsnetbridge/proxy.go',
      'go.mod',
      'go.sum',
      'hook/build.dart',
      'hook/stub.c',
    ]) {
      output.dependencies.add(_file(input, relative));
    }
  });
}

/// Go arguments shared by every Go build. `ts_omit_logtail`
/// compiles out the networking library's diagnostic log uploader, so the
/// client has no path that sends those logs to the vendor (#3786).
List<String> _goBuildArgs(String buildMode, String out) => [
  'build',
  '-trimpath',
  '-ldflags',
  '-s -w',
  '-tags',
  'ts_omit_logtail',
  '-buildmode',
  buildMode,
  '-o',
  out,
  './cmd/tsnetbridge',
];

/// Joins the tailnet. Fails with a fix when Go or the mobile toolchain is
/// missing, because a silent "not found" does not say what to install.
Future<void> _buildGo(HookInput input, CodeConfig code, Uri out) async {
  final go = _requireGo();
  final root = _rootPath(input);
  if (code.targetOS != OS.iOS) {
    final environment = switch (code.targetOS) {
      OS.android => _androidCgoEnv(code),
      OS.macOS => await _macCgoEnv(code),
      _ => _linuxCgoEnv(code),
    };
    await _run(
      go,
      _goBuildArgs('c-shared', out.toFilePath()),
      workingDirectory: root,
      environment: environment,
    );
    return;
  }

  final sdk = code.iOS.targetSdk.type;
  final sdkPath = await _xcrun(['--sdk', sdk, '--show-sdk-path']);
  final arch = _clangArch(code.targetArchitecture);
  final min = sdk == IOSSdk.iPhoneSimulator.type
      ? '-mios-simulator-version-min=${code.iOS.targetVersion}.0'
      : '-miphoneos-version-min=${code.iOS.targetVersion}.0';
  final flags = '-arch $arch -isysroot $sdkPath $min';
  final compiler =
      code.cCompiler?.compiler.toFilePath() ??
      await _xcrun(['--sdk', sdk, '--find', 'clang']);
  final archive = input.outputDirectory.resolve('lib$_name.a');
  await _run(
    go,
    _goBuildArgs('c-archive', archive.toFilePath()),
    workingDirectory: root,
    environment: {
      'CGO_ENABLED': '1',
      'GOOS': 'ios',
      'GOARCH': _goArch(code.targetArchitecture),
      'CC': compiler,
      'CGO_CFLAGS': flags,
      'CGO_LDFLAGS': flags,
    },
  );
  await _run(compiler, [
    '-dynamiclib',
    '-arch',
    arch,
    '-isysroot',
    sdkPath,
    min,
    '-Wl,-all_load',
    archive.toFilePath(),
    '-framework',
    'CoreFoundation',
    '-framework',
    'Security',
    '-framework',
    'Foundation',
    '-lresolv',
    '-install_name',
    '@rpath/${code.targetOS.dylibFileName(_name)}',
    '-Wl,-headerpad_max_install_names',
    '-o',
    out.toFilePath(),
  ]);
}

/// A desktop stand-in. It does not join a tailnet.
Future<void> _buildStub(HookInput input, CodeConfig code, Uri out) async {
  final source = _file(input, 'hook/stub.c').toFilePath();
  final toolchain = code.cCompiler;
  final prompt = code.targetOS == OS.windows
      ? toolchain?.windows.developerCommandPrompt
      : null;
  if (toolchain != null && prompt != null) {
    await _run(
      'cmd.exe',
      msvcStubArgs(
        environmentScript: prompt.script.toFilePath(),
        environmentArgs: prompt.arguments,
        compiler: toolchain.compiler.toFilePath(),
        source: source,
        out: out.toFilePath(),
      ),
      // cl writes stub.obj and the import library to the working directory.
      workingDirectory: input.outputDirectory.toFilePath(),
    );
    return;
  }
  final compiler =
      toolchain?.compiler.toFilePath() ??
      _findOnPath('cc') ??
      _findOnPath('clang') ??
      _findOnPath('gcc');
  if (compiler == null) {
    throw StateError(
      code.targetOS == OS.windows
          ? 'No C compiler for the desktop tailnet stub. Install Visual Studio '
                'with the "Desktop development with C++" workload.'
          : 'No C compiler for the desktop tailnet stub. Install gcc or clang.',
    );
  }
  await _run(compiler, [
    '-shared',
    if (code.targetOS != OS.windows) '-fPIC',
    '-o',
    out.toFilePath(),
    source,
  ]);
}

/// The `cmd.exe` arguments that build the stub at [source] into [out] with
/// MSVC. `cl` finds its headers and libraries only in the environment that
/// Visual Studio's [environmentScript] sets, so both run in one shell.
List<String> msvcStubArgs({
  required String environmentScript,
  required List<String> environmentArgs,
  required String compiler,
  required String source,
  required String out,
}) => [
  '/d',
  '/c',
  'call',
  environmentScript,
  ...environmentArgs,
  '>nul',
  '&&',
  compiler,
  '/nologo',
  '/LD',
  source,
  '/Fe:$out',
];

String _requireGo() {
  final found =
      _findOnPath('go') ??
      _firstExisting(const ['/usr/local/go/bin/go', '/opt/homebrew/bin/go']);
  if (found != null) return found;
  throw StateError(
    'Go is required to build the embedded tailnet for iOS, Android, Linux, and '
    'macOS. Install Go and put it on PATH.',
  );
}

Map<String, String> _androidCgoEnv(CodeConfig code) {
  final compiler = _compiler(
    code,
    'The Android NDK clang was not provided. Install the NDK; Flutter does '
    'that with the Android SDK.',
  );
  final api = code.android.targetNdkApi;
  final triple = _androidTriple(code.targetArchitecture);
  final target = '--target=$triple$api';
  return {
    'CGO_ENABLED': '1',
    'GOOS': 'android',
    'GOARCH': _goArch(code.targetArchitecture),
    if (code.targetArchitecture == Architecture.arm) 'GOARM': '7',
    'CC': compiler,
    'CGO_CFLAGS': '$target -fPIC -O2',
    'CGO_LDFLAGS': target,
  };
}

/// Xcode's toolchain clang has no default SDK, and the hook runner drops
/// SDKROOT, so the build names the SDK itself. A release build runs this hook
/// once per architecture and joins the results, so each names its own. Flutter
/// rewrites the install name when it bundles the library, which needs the
/// header padding.
Future<Map<String, String>> _macCgoEnv(CodeConfig code) async {
  final sdkPath = await _xcrun(const ['--sdk', 'macosx', '--show-sdk-path']);
  final flags =
      '-arch ${_clangArch(code.targetArchitecture)} -isysroot $sdkPath '
      '-mmacosx-version-min=${code.macOS.targetVersion}.0';
  return {
    'CGO_ENABLED': '1',
    'GOOS': 'darwin',
    'GOARCH': _goArch(code.targetArchitecture),
    'CC':
        code.cCompiler?.compiler.toFilePath() ??
        await _xcrun(const ['--sdk', 'macosx', '--find', 'clang']),
    'CGO_CFLAGS': '$flags -O2',
    'CGO_LDFLAGS':
        '$flags -Wl,-install_name,@rpath/${code.targetOS.dylibFileName(_name)} '
        '-Wl,-headerpad_max_install_names',
  };
}

Map<String, String> _linuxCgoEnv(CodeConfig code) {
  if (code.targetArchitecture != Architecture.x64 &&
      code.targetArchitecture != Architecture.arm64) {
    throw UnsupportedError(
      'No Linux tailnet build for ${code.targetArchitecture.name}.',
    );
  }
  final compiler =
      code.cCompiler?.compiler.toFilePath() ??
      _findOnPath('cc') ??
      _findOnPath('clang') ??
      _findOnPath('gcc');
  if (compiler == null || compiler.isEmpty) {
    throw StateError(
      'No C compiler for the Linux tailnet library. Install clang or gcc.',
    );
  }
  return {
    'CGO_ENABLED': '1',
    'GOOS': 'linux',
    'GOARCH': _goArch(code.targetArchitecture),
    'CC': compiler,
    'CGO_CFLAGS': '-fPIC -O2',
  };
}

String _compiler(CodeConfig code, String missing) {
  final compiler = code.cCompiler?.compiler.toFilePath();
  if (compiler == null || compiler.isEmpty) throw StateError(missing);
  return compiler;
}

Future<String> _xcrun(List<String> args) async {
  final result = await Process.run('xcrun', args);
  if (result.exitCode != 0) {
    throw StateError(
      'xcrun ${args.join(' ')} failed. Install Xcode command line tools.\n'
      '${result.stderr}',
    );
  }
  return (result.stdout as String).trim();
}

Future<void> _run(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
}) async {
  final result = await Process.run(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment == null
        ? null
        : {...Platform.environment, ...environment},
  );
  if (result.exitCode != 0) {
    throw StateError(
      '$executable ${args.join(' ')} failed (${result.exitCode}).\n'
      '${result.stdout}\n${result.stderr}',
    );
  }
}

String _goArch(Architecture arch) {
  if (arch == Architecture.arm64 || arch == Architecture.arm64e) return 'arm64';
  if (arch == Architecture.arm) return 'arm';
  if (arch == Architecture.x64) return 'amd64';
  if (arch == Architecture.ia32) return '386';
  if (arch == Architecture.riscv64) return 'riscv64';
  throw UnsupportedError('No Go architecture for ${arch.name}.');
}

String _clangArch(Architecture arch) {
  if (arch == Architecture.arm64) return 'arm64';
  if (arch == Architecture.arm64e) return 'arm64e';
  if (arch == Architecture.x64) return 'x86_64';
  throw UnsupportedError('No Apple architecture for ${arch.name}.');
}

String _androidTriple(Architecture arch) {
  if (arch == Architecture.arm64) return 'aarch64-linux-android';
  if (arch == Architecture.arm) return 'armv7a-linux-androideabi';
  if (arch == Architecture.x64) return 'x86_64-linux-android';
  if (arch == Architecture.ia32) return 'i686-linux-android';
  if (arch == Architecture.riscv64) return 'riscv64-linux-android';
  throw UnsupportedError('No Android architecture for ${arch.name}.');
}

Uri _file(HookInput input, String relative) {
  final root = input.packageRoot;
  final base = root.path.endsWith('/')
      ? root
      : root.replace(path: '${root.path}/');
  return base.resolve(relative);
}

String _rootPath(HookInput input) => _file(input, '').toFilePath();

String? _findOnPath(String name) => findOnPath(
  name,
  path: Platform.environment['PATH'] ?? '',
  isWindows: Platform.isWindows,
);

/// The first executable called [name] in the directories [path] lists, or
/// null. Windows separates them with `;` and names the file `<name>.exe`.
String? findOnPath(
  String name, {
  required String path,
  required bool isWindows,
}) {
  for (final dir in path.split(isWindows ? ';' : ':')) {
    if (dir.isEmpty) continue;
    final candidate = '$dir/$name${isWindows ? '.exe' : ''}';
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

String? _firstExisting(List<String> paths) {
  for (final path in paths) {
    if (File(path).existsSync()) return path;
  }
  return null;
}
