// cspell:words aarch64 androideabi buildmode cgo CFLAGS dylib dynamiclib ffi GOARM headerpad iphoneos iphonesimulator isysroot ldflags lresolv macosx mingw mios mmacosx miphoneos ndk rpath SDKROOT sysroot trimpath tsnetbridge

/// Compiles the embedded tailnet library the iOS, Android, Linux, macOS, and
/// Windows app loads (#1881, #4097, #5676, #5677).
///
/// Android, Linux, macOS, and Windows build a Go c-shared library. iOS is a Go
/// c-archive relinked into a dynamic library, which is what Flutter bundles. Windows
/// needs MinGW-w64: cgo cannot use the MSVC compiler Flutter hands the hook.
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

    await _buildGo(input, code, out);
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
      OS.android => androidCgoEnv(
        architecture: code.targetArchitecture,
        targetNdkApi: code.android.targetNdkApi,
        compiler: code.cCompiler?.compiler.toFilePath(),
      ),
      OS.macOS => await _macCgoEnv(code),
      OS.windows => windowsCgoEnv(
        architecture: code.targetArchitecture,
        compiler: _findOnPath('x86_64-w64-mingw32-gcc') ?? _findOnPath('gcc'),
      ),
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
      ? '-mios-simulator-version-min=${code.iOS.deploymentVersion.major}.0'
      : '-miphoneos-version-min=${code.iOS.deploymentVersion.major}.0';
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

String _requireGo() {
  final found =
      _findOnPath('go') ??
      _firstExisting(const ['/usr/local/go/bin/go', '/opt/homebrew/bin/go']);
  if (found != null) return found;
  throw StateError(
    'Go is required to build the embedded tailnet for iOS, Android, Linux, '
    'macOS, and Windows. Install Go and put it on PATH.',
  );
}

/// The environment that builds the Android library with [compiler], an Android
/// NDK clang. Explicit 16 KB ELF page alignment is required on 64-bit Android
/// targets even when an older NDK (such as NDK r27 via `ANDROID_NDK_HOME`) is
/// selected before Gradle runs.
Map<String, String> androidCgoEnv({
  required Architecture architecture,
  required int targetNdkApi,
  required String? compiler,
}) {
  if (compiler == null || compiler.isEmpty) {
    throw StateError(
      'The Android NDK clang was not provided. Install the NDK; Flutter does '
      'that with the Android SDK.',
    );
  }
  final triple = _androidTriple(architecture);
  final target = '--target=$triple$targetNdkApi';
  return {
    'CGO_ENABLED': '1',
    'GOOS': 'android',
    'GOARCH': _goArch(architecture),
    if (architecture == Architecture.arm) 'GOARM': '7',
    'CC': compiler,
    'CGO_CFLAGS': '$target -fPIC -O2',
    'CGO_LDFLAGS': '$target -Wl,-z,max-page-size=16384',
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
      '-mmacosx-version-min=${code.macOS.deploymentVersion.major}.0';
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

/// The environment that builds the Windows library with [compiler], a
/// MinGW-w64 gcc. It links statically, so the library needs no MinGW DLL beside
/// it.
Map<String, String> windowsCgoEnv({
  required Architecture architecture,
  required String? compiler,
}) {
  if (architecture != Architecture.x64) {
    throw UnsupportedError(
      'No Windows tailnet build for ${architecture.name}.',
    );
  }
  if (compiler == null) {
    throw StateError(
      'No MinGW-w64 gcc for the Windows tailnet library. Install it with '
      '`winget install BrechtSanders.WinLibs.POSIX.UCRT`, or put the bin '
      'directory of an x86_64 MinGW-w64 on PATH, then open a new terminal.',
    );
  }
  return {
    'CGO_ENABLED': '1',
    'GOOS': 'windows',
    'GOARCH': _goArch(architecture),
    'CC': '"$compiler"',
    'CGO_CFLAGS': '-O2',
    'CGO_LDFLAGS': '-static',
  };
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
