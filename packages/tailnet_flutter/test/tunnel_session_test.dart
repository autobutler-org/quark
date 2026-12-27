import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailnet_flutter/services/enrollment_store.dart';
import 'package:tailnet_flutter/services/file_enrollment_store.dart';
import 'package:tailnet_flutter/services/tunnel_exception.dart';
import 'package:tailnet_flutter/services/tunnel_session.dart';

typedef _StartCall = ({
  String stateDir,
  String controlUrl,
  String authKey,
  String hostname,
  String upstream,
  String certSha256,
  bool allowAlreadyRunning,
  bool background,
});

TunnelStart _failed(TunnelErrorCode code) =>
    (port: 0, token: '', error: TunnelException(code, 'test'));

Matcher _throwsCode(TunnelErrorCode code) =>
    throwsA(isA<TunnelException>().having((e) => e.code, 'code', code));

/// Keeps enrollments in memory, as an app with its own storage would.
class _MemoryStore implements EnrollmentStore {
  final saved = <String, TunnelConfig>{};
  bool refusesWrites = false;

  @override
  Future<TunnelConfig?> read(String host) async => saved[host];

  @override
  Future<void> write(String host, TunnelConfig config) async {
    if (refusesWrites) throw const FileSystemException('locked');
    saved[host] = config;
  }

  @override
  Future<void> delete(String host) async => saved.remove(host);

  @override
  Future<void> clear() async => saved.clear();
}

void main() {
  const hostA = 'https://home.local';
  const hostB = 'https://cabin.local';
  const hostC = 'https://office.local';
  const controlA = 'https://headscale-a.example';
  const controlB = 'https://headscale-b.example';
  const upstreamA = 'http://100.64.0.10:8080';
  const upstreamB = 'http://100.64.0.20:8080';
  const upstreamC = 'http://100.64.0.30:8080';

  late Directory root;
  late List<_StartCall> starts;
  late int stops;
  late bool nativeRunning;
  late int nextPort;
  late TunnelStart Function(_StartCall call)? onStart;
  late bool probeHealthy;
  late int hostSequence;
  late int backgroundStops;
  late void Function()? onBackgroundStop;
  late Completer<void>? startGate;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('tunnel_session_test_');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    starts = [];
    stops = 0;
    nativeRunning = false;
    nextPort = 41000;
    onStart = null;
    probeHealthy = true;
    hostSequence = 0;
    backgroundStops = 0;
    onBackgroundStop = null;
    startGate = null;
  });

  TunnelSessionManager buildManager({
    Future<bool> Function(String proxyUrl)? Function()? healthProbe,
    EnrollmentStore? store,
  }) {
    return TunnelSessionManager(
      store: store,
      rootDir: () async => root,
      generateHostname: () => 'phone-${++hostSequence}',
      healthProbe:
          healthProbe ??
          () =>
              (_) async => probeHealthy,
      statusNative: () async => {
        'state': nativeRunning ? 'Running' : 'Stopped',
        'tailnetIPs': const <String>[],
        'port': nativeRunning ? nextPort - 1 : 0,
        'error': '',
      },
      startNative:
          ({
            required String stateDir,
            required String controlUrl,
            required String authKey,
            required String hostname,
            required String upstream,
            required String certSha256,
            required bool allowAlreadyRunning,
            required bool background,
          }) async {
            final call = (
              stateDir: stateDir,
              controlUrl: controlUrl,
              authKey: authKey,
              hostname: hostname,
              upstream: upstream,
              certSha256: certSha256,
              allowAlreadyRunning: allowAlreadyRunning,
              background: background,
            );
            starts.add(call);
            if (startGate case final gate?) await gate.future;
            final override = onStart?.call(call);
            if (override != null) {
              if (override.error == null) {
                await Directory(stateDir).create(recursive: true);
                await File('$stateDir/node.state').writeAsString(hostname);
                nativeRunning = true;
              }
              return override;
            }
            await Directory(stateDir).create(recursive: true);
            await File('$stateDir/node.state').writeAsString(hostname);
            nativeRunning = true;
            return (port: nextPort++, token: 'token-$nextPort', error: null);
          },
      stopNative: () async {
        stops++;
        nativeRunning = false;
      },
      stopBackgroundNative: () async {
        backgroundStops++;
        onBackgroundStop?.call();
      },
    );
  }

  test(
    'isolates stateDir and tunnel.json per Quark and stops prior node',
    () async {
      final manager = buildManager();

      await manager.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );
      await manager.enroll(
        controlUrl: controlB,
        authKey: 'key-b',
        upstream: upstreamB,
        host: hostB,
      );

      expect(starts, hasLength(2));
      expect(
        starts[0].stateDir,
        TunnelSessionManager.statePath(
          FileEnrollmentStore.hostDir(root, hostA),
        ),
      );
      expect(
        starts[1].stateDir,
        TunnelSessionManager.statePath(
          FileEnrollmentStore.hostDir(root, hostB),
        ),
      );
      expect(starts[0].stateDir, isNot(starts[1].stateDir));
      expect(starts[0].allowAlreadyRunning, isFalse);
      expect(starts[1].allowAlreadyRunning, isFalse);
      expect(stops, 1, reason: 'enrolling Quark B stops Quark A first');

      final cfgA =
          jsonDecode(
                await File(
                  '${FileEnrollmentStore.hostDir(root, hostA).path}/tunnel.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      final cfgB =
          jsonDecode(
                await File(
                  '${FileEnrollmentStore.hostDir(root, hostB).path}/tunnel.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      expect(cfgA['controlUrl'], controlA);
      expect(cfgA['upstream'], upstreamA);
      expect(cfgA['hostname'], 'phone-1');
      expect(cfgB['controlUrl'], controlB);
      expect(cfgB['upstream'], upstreamB);
      expect(cfgB['hostname'], 'phone-2');
    },
  );

  test(
    'failed enroll refuses already-running bridge without clobbering tunnel.json',
    () async {
      final manager = buildManager();
      await manager.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );

      onStart = (_) => _failed(TunnelErrorCode.alreadyRunning);
      await expectLater(
        manager.enroll(
          controlUrl: controlB,
          authKey: 'key-b',
          upstream: upstreamB,
          host: hostA,
        ),
        _throwsCode(TunnelErrorCode.alreadyRunning),
      );

      final cfgA =
          jsonDecode(
                await File(
                  '${FileEnrollmentStore.hostDir(root, hostA).path}/tunnel.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      expect(cfgA['controlUrl'], controlA);
      expect(cfgA['upstream'], upstreamA);
    },
  );

  test(
    'switching between paired Quarks stops old node and starts target node',
    () async {
      final manager = buildManager();
      await manager.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );
      await manager.enroll(
        controlUrl: controlB,
        authKey: 'key-b',
        upstream: upstreamB,
        host: hostB,
      );
      starts.clear();
      stops = 0;

      final proxy = await manager.proxyUrl(upstreamA, host: hostA);
      expect(proxy, startsWith('http://127.0.0.1:'));
      expect(stops, 1);
      expect(starts.single.controlUrl, controlA);
      expect(starts.single.upstream, upstreamA);
      expect(starts.single.authKey, isEmpty);
      expect(
        starts.single.stateDir,
        TunnelSessionManager.statePath(
          FileEnrollmentStore.hostDir(root, hostA),
        ),
      );

      // Calling warm for Quark B stops Quark A and rejoins B in its own dir.
      await manager.warm(upstreamB, host: hostB);
      expect(stops, 2);
      expect(starts, hasLength(2));
      expect(starts.last.controlUrl, controlB);
      expect(starts.last.upstream, upstreamB);
      expect(
        starts.last.stateDir,
        TunnelSessionManager.statePath(
          FileEnrollmentStore.hostDir(root, hostB),
        ),
      );
    },
  );

  test(
    'switching to an unpaired Quark stops running node and returns null',
    () async {
      final manager = buildManager();
      await manager.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );
      expect(manager.running, isTrue);
      stops = 0;

      expect(await manager.proxyUrl(upstreamC, host: hostC), isNull);
      expect(stops, 1);
      expect(manager.running, isFalse);
      expect(nativeRunning, isFalse);
    },
  );

  group('certificate pin (#5655)', () {
    final pin = 'a1' * 32;
    final newPin = 'b2' * 32;

    Future<Map<String, dynamic>> saved() async =>
        jsonDecode(
              await File(
                '${FileEnrollmentStore.hostDir(root, hostA).path}/tunnel.json',
              ).readAsString(),
            )
            as Map<String, dynamic>;

    Future<TunnelSessionManager> enrolled({
      String controlUrl = controlA,
      required String certSha256,
    }) async {
      final manager = buildManager();
      await manager.enroll(
        controlUrl: controlUrl,
        authKey: 'key-a',
        upstream: upstreamA,
        certSha256: certSha256,
        host: hostA,
      );
      return manager;
    }

    for (final control in [controlA, controlB]) {
      test('enroll starts and saves the node with it on $control', () async {
        await enrolled(controlUrl: control, certSha256: pin);

        expect(starts.single.controlUrl, control);
        expect(starts.single.certSha256, pin);
        expect((await saved())['certSha256'], pin);
      });
    }

    test('a later run of the app starts with the saved one', () async {
      await enrolled(certSha256: pin);
      starts.clear();

      await buildManager().warm(upstreamA, host: hostA);

      expect(starts.single.certSha256, pin);
      expect((await saved())['certSha256'], pin);
    });

    test(
      'warm and proxyUrl restart a running node only on a new one',
      () async {
        final manager = await enrolled(certSha256: '');
        starts.clear();

        await manager.warm(upstreamA, certSha256: pin, host: hostA);
        expect((stops, starts.single.certSha256), (1, pin));

        await manager.warm(upstreamA, certSha256: pin, host: hostA);
        await manager.proxyUrl(upstreamA, certSha256: pin, host: hostA);
        expect((stops, starts.length), (1, 1));

        await manager.proxyUrl(upstreamA, certSha256: newPin, host: hostA);
        expect((stops, starts.last.certSha256), (2, newPin));
        expect((await saved())['certSha256'], newPin);
      },
    );

    test('resume restarts with it', () async {
      final manager = await enrolled(certSha256: pin);
      probeHealthy = false;

      await manager.resume();

      expect(starts, hasLength(2));
      expect(starts.last.certSha256, pin);
    });
  });

  test('warm with empty upstream stops whichever node is active', () async {
    final manager = buildManager();
    await manager.enroll(
      controlUrl: controlA,
      authKey: 'key-a',
      upstream: upstreamA,
      host: hostA,
    );
    stops = 0;

    await manager.warm('');
    expect(stops, 1);
    expect(manager.running, isFalse);
    expect(manager.activeHost, isNull);
  });

  test(
    'forget(host) deletes only that Quark and leaves other Quarks intact',
    () async {
      final manager = buildManager();
      await manager.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );
      await manager.enroll(
        controlUrl: controlB,
        authKey: 'key-b',
        upstream: upstreamB,
        host: hostB,
      );
      stops = 0;

      // Currently active is B, so forgetting A keeps B running and untouched.
      await manager.forget(host: hostA);
      expect(stops, 0);
      expect(manager.running, isTrue);
      expect(await FileEnrollmentStore.hostDir(root, hostA).exists(), isFalse);
      expect(await FileEnrollmentStore.hostDir(root, hostB).exists(), isTrue);

      // Forgetting B while B is running stops B and removes its directory.
      await manager.forget(host: hostB);
      expect(stops, 1);
      expect(manager.running, isFalse);
      expect(await FileEnrollmentStore.hostDir(root, hostB).exists(), isFalse);
    },
  );

  test('migrates legacy root state once to the matching upstream only', () async {
    final legacyState = Directory('${root.path}/state');
    await legacyState.create(recursive: true);
    await File('${legacyState.path}/tailscaled.state').writeAsString('legacy');
    await File('${root.path}/tunnel.json').writeAsString(
      jsonEncode({
        'controlUrl': controlA,
        'hostname': 'phone-legacy',
        'upstream': '$upstreamA/',
      }),
    );

    final manager = buildManager();
    // Checking Quark B first must NOT claim Quark A's legacy state.
    expect(await manager.proxyUrl(upstreamB, host: hostB), isNull);
    expect(starts, isEmpty);
    expect(await legacyState.exists(), isTrue);

    // Checking Quark A claims the legacy directory and removes it from root.
    final proxy = await manager.proxyUrl(upstreamA, host: hostA);
    expect(proxy, isNotNull);
    expect(starts, hasLength(1));
    expect(starts.single.hostname, 'phone-legacy');
    expect(starts.single.controlUrl, controlA);
    expect(await legacyState.exists(), isFalse);
    expect(await File('${root.path}/tunnel.json').exists(), isFalse);
    expect(
      await File(
        '${TunnelSessionManager.statePath(FileEnrollmentStore.hostDir(root, hostA))}/tailscaled.state',
      ).readAsString(),
      'legacy',
    );
  });

  test(
    'resume restarts an unhealthy node in the active Quark stateDir',
    () async {
      final manager = buildManager();
      await manager.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );
      await manager.enroll(
        controlUrl: controlB,
        authKey: 'key-b',
        upstream: upstreamB,
        host: hostB,
      );
      starts.clear();
      stops = 0;

      probeHealthy = false;
      await manager.resume();
      expect(stops, 1);
      expect(starts, hasLength(1));
      expect(starts.single.controlUrl, controlB);
      expect(starts.single.upstream, upstreamB);
      expect(
        starts.single.stateDir,
        TunnelSessionManager.statePath(
          FileEnrollmentStore.hostDir(root, hostB),
        ),
      );
    },
  );

  test('names a new node after the kind of device it is on', () {
    final prefix = Platform.isMacOS
        ? 'mac'
        : Platform.isLinux || Platform.isWindows
        ? Platform.operatingSystem
        : 'phone';
    expect(
      TunnelSessionManager.defaultHostname(),
      matches(RegExp('^$prefix-[0-9a-f]{8}\$')),
    );
  });

  test(
    'enforces 0700 directory and 0600 tunnel.json permissions on POSIX',
    () async {
      if (!Platform.isLinux && !Platform.isMacOS) return;
      await Process.run('chmod', ['755', root.path]);
      final manager = buildManager();

      await manager.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );

      final hostsDir = Directory('${root.path}/hosts');
      final hostDir = FileEnrollmentStore.hostDir(root, hostA);
      final stateDir = Directory(TunnelSessionManager.statePath(hostDir));
      final configFile = File('${hostDir.path}/tunnel.json');

      for (final dir in [root, hostsDir, hostDir, stateDir]) {
        final mode = (await dir.stat()).mode & 0x1ff;
        expect(mode, 0x1c0, reason: '${dir.path} should be 0700');
      }
      final fileMode = (await configFile.stat()).mode & 0x1ff;
      expect(fileMode, 0x180, reason: '${configFile.path} should be 0600');
    },
  );

  group('an injected enrollment store', () {
    late _MemoryStore store;
    setUp(() => store = _MemoryStore());

    Future<void> enroll(TunnelSessionManager manager, String host) =>
        manager.enroll(
          controlUrl: controlA,
          authKey: 'key',
          upstream: upstreamA,
          host: host,
        );

    test('holds the enrollment, and nothing else writes it to disk', () async {
      await enroll(buildManager(store: store), hostA);

      expect(
        store.saved[hostA],
        const TunnelConfig(
          controlUrl: controlA,
          hostname: 'phone-1',
          upstream: upstreamA,
        ),
      );
      final dir = FileEnrollmentStore.hostDir(root, hostA);
      expect(FileEnrollmentStore.configFile(dir).existsSync(), isFalse);

      starts.clear();
      await buildManager(store: store).warm(upstreamB, host: hostA);
      expect(starts.single.controlUrl, controlA);
      expect(starts.single.hostname, 'phone-1');
      expect(store.saved[hostA]!.upstream, upstreamB);
    });

    test('forgets one host, or all of them', () async {
      final manager = buildManager(store: store);
      for (final host in [hostA, hostB, hostC]) {
        await enroll(manager, host);
      }

      await manager.forget(host: hostA);
      expect(store.saved.keys, [hostB, hostC]);
      await manager.forget();
      expect(store.saved, isEmpty);
    });

    test('that refuses the enrollment leaves no node running', () async {
      store.refusesWrites = true;
      final manager = buildManager(store: store);

      await expectLater(
        enroll(manager, hostA),
        _throwsCode(TunnelErrorCode.stateUnavailable),
      );
      expect(manager.running, isFalse);
      expect(nativeRunning, isFalse);
    });

    test('takes over an enrollment from the legacy file', () async {
      await Directory('${root.path}/state').create();
      await File('${root.path}/state/node.state').writeAsString('legacy');
      final legacy = File('${root.path}/tunnel.json');
      await legacy.writeAsString(
        jsonEncode({
          'controlUrl': controlA,
          'hostname': 'phone-legacy',
          'upstream': upstreamA,
        }),
      );

      await buildManager(store: store).warm(upstreamA, host: hostA);

      expect(store.saved[hostA]!.hostname, 'phone-legacy');
      expect(starts.single.hostname, 'phone-legacy');
      expect(legacy.existsSync(), isFalse);
    });
  });

  test('a damaged tunnel.json reads as no enrollment', () async {
    final store = FileEnrollmentStore(() async => root);
    for (final text in ['{', '[]']) {
      await File('${root.path}/tunnel.json').writeAsString(text);
      expect(await FileEnrollmentStore.readFrom(root), isNull);
    }
    expect(await store.read(hostA), isNull);
    await store.delete(hostA);
  });

  group('a background run (#5566)', () {
    /// Leaves a node's state on disk for [hostA], as an earlier run of the app
    /// that paired would have, and none running.
    Future<void> paired() async {
      final app = buildManager();
      await app.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );
      await app.warm('');
      starts.clear();
      stops = 0;
    }

    test('starts its own node and stops only that', () async {
      await paired();
      final manager = buildManager();

      final url = await manager.proxyUrl(
        upstreamA,
        host: hostA,
        background: true,
      );
      expect(url, 'http://127.0.0.1:${manager.port}');
      expect(starts.single.background, isTrue);

      await manager.stopBackground();
      expect(manager.running, isFalse);
      expect(backgroundStops, greaterThan(0));
      expect(stops, 0, reason: 'the plain stop would end the app\'s node too');
    });

    test('is never started for a phone that has not paired', () async {
      final manager = buildManager();
      expect(
        await manager.proxyUrl(upstreamA, host: hostA, background: true),
        isNull,
      );
      expect(starts, isEmpty);
    });

    test('leaves this manager\'s own foreground node running', () async {
      await paired();
      final manager = buildManager();
      final own = await manager.proxyUrl(upstreamA, host: hostA);

      expect(
        await manager.proxyUrl(upstreamA, host: hostA, background: true),
        own,
      );
      await manager.stopBackground();

      expect(starts, hasLength(1));
      expect(manager.running, isTrue);
    });

    test('the app starts its own node over a background one', () async {
      await paired();
      final manager = buildManager();
      await manager.proxyUrl(upstreamA, host: hostA, background: true);

      await manager.proxyUrl(upstreamA, host: hostA);

      expect(starts.map((s) => s.background), [true, false]);
    });

    test('a stop reaches a start that is still connecting', () async {
      await paired();
      final gate = startGate = Completer<void>();
      onStart = (_) => _failed(TunnelErrorCode.stopped);
      onBackgroundStop = () {
        if (starts.isNotEmpty && !gate.isCompleted) gate.complete();
      };
      final manager = buildManager();
      final url = manager.proxyUrl(upstreamA, host: hostA, background: true);
      while (starts.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }

      await manager.stopBackground();

      expect(await url, isNull);
      expect(manager.running, isFalse);
    });

    test('a stop keeps a queued start from beginning', () async {
      await paired();
      final manager = buildManager();
      final url = manager.proxyUrl(upstreamA, host: hostA, background: true);
      await manager.stopBackground();
      expect(await url, isNull);
      expect(starts, isEmpty);
    });

    test('is stopped before the saved state is deleted', () async {
      await paired();
      final manager = buildManager();
      final dir = FileEnrollmentStore.hostDir(root, hostA);
      var existed = false;
      onBackgroundStop = () => existed = dir.existsSync();

      await manager.forget(host: hostA);

      expect(existed, isTrue);
      expect(dir.existsSync(), isFalse);
    });
  });

  group('enrolling on another control server (#5660)', () {
    Future<(TunnelSessionManager, File)> enrolled({
      EnrollmentStore? store,
    }) async {
      final manager = buildManager(store: store);
      await manager.enroll(
        controlUrl: controlA,
        authKey: 'key-a',
        upstream: upstreamA,
        host: hostA,
      );
      final state = Directory(
        TunnelSessionManager.statePath(
          FileEnrollmentStore.hostDir(root, hostA),
        ),
      );
      final node = File('${state.path}/node-a')..writeAsStringSync('a');
      return (manager, node);
    }

    test('starts from an empty state directory', () async {
      final (manager, node) = await enrolled();
      bool? hadOldNode;
      onStart = (_) {
        hadOldNode = node.existsSync();
        return (port: 42000, token: 'token', error: null);
      };
      await manager.enroll(
        controlUrl: controlB,
        authKey: 'key-b',
        upstream: upstreamA,
        host: hostA,
      );
      expect(hadOldNode, isFalse);
      expect(node.existsSync(), isFalse);
      expect(Directory('${node.parent.path}.previous').existsSync(), isFalse);
      expect(manager.config!.controlUrl, controlB);
    });

    test('puts the old node back when it does not start', () async {
      final (manager, node) = await enrolled();
      onStart = (_) => _failed(TunnelErrorCode.joinFailed);
      await expectLater(
        manager.enroll(
          controlUrl: controlB,
          authKey: 'key-b',
          upstream: upstreamA,
          host: hostA,
        ),
        _throwsCode(TunnelErrorCode.joinFailed),
      );
      expect(node.existsSync(), isTrue);

      onStart = null;
      await manager.proxyUrl(upstreamA, host: hostA);
      expect(starts.last.controlUrl, controlA);
    });

    test('puts the old node back when the enrollment is not saved', () async {
      final store = _MemoryStore();
      final (manager, node) = await enrolled(store: store);
      store.refusesWrites = true;
      await expectLater(
        manager.enroll(
          controlUrl: controlB,
          authKey: 'key-b',
          upstream: upstreamA,
          host: hostA,
        ),
        _throwsCode(TunnelErrorCode.stateUnavailable),
      );
      expect(node.existsSync(), isTrue);
      expect(store.saved[hostA]!.controlUrl, controlA);
    });
  });
}
