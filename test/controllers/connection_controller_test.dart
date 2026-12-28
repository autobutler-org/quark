import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/services/app_tunnel.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/connection_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_config.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

const _lan = 'https://quark.local';
const _remote = 'http://100.64.0.7:80';
const _runProxy = 'http://127.0.0.1:41000';

/// The address switching behind #1880, with every probe injected: which
/// address wins, when the app moves back home, the offline backoff, and how
/// the remote address is learned and forgotten.
void main() {
  late HostEntry? host;
  late Set<String> answering;
  late List<String> probed;
  late RemoteAccessStatus? status;
  late List<(String, String?)> saved;
  late List<(String, String, String)> supportSaved;
  late Map<String, StoredPairing> pairings;
  late Map<String, StoredPause> pauses;
  late int pairCalls;
  late int statusReads;
  late List<StoredPairing> enrolled;
  late List<String> warmed;
  late TunnelStatus? node;
  late Object? pairFailure;
  late Completer<void>? pairGate;
  late int forgotten;
  late Object? enrollFailure;
  late DateTime Function() clock;
  late List<String> backgroundStarts;
  late int backgroundStops;
  late Set<String> silentServices;
  late List<String> serviceProbes;
  late Set<String> tooOld;

  const paired = PairedDevice(
    authKey: 'key',
    controlUrl: 'https://control.example',
    quarkAddress: _remote,
  );

  // A widget test checks for pending timers before tear-down runs, so it
  // disposes the controller itself and passes autoDispose: false.
  ConnectionController build({
    Future<bool> Function(String address)? probe,
    bool autoDispose = true,
    Listenable? hostChanges,
    Future<String?> Function(String upstream, {String host})? embeddedProxy,
    bool? hasOnDeviceNode,
    Future<void> Function(String upstream, {String host})? warmEmbeddedTunnel,
    Future<void> Function({String host})? forgetEmbeddedTunnel,
    Future<void> Function({
      required String controlUrl,
      required String authKey,
      required String upstream,
      String host,
    })?
    enroll,
    Future<PairedDevice> Function()? pairDevice,
    void Function(void Function(Future<void> reconnected) onResume)?
    watchEmbeddedTunnel,
    Future<String?> Function(String upstream, {String host})? backgroundProxy,
    Future<StoredPause?> Function(String host)? requirePause,
    Future<void> Function()? reconnect,
  }) {
    final c = ConnectionController(
      activeHostChanges: hostChanges ?? ChangeNotifier(),
      probe:
          probe ??
          (address) async {
            probed.add(address);
            return answering.contains(address);
          },
      isTooOld: (address) async => tooOld.contains(address),
      readRemoteAccess: () async {
        statusReads++;
        return status;
      },
      activeHost: () => host,
      saveRemoteAddress: (h, r) async {
        saved.add((h, r));
        final current = host;
        if (current != null && current.hostAddress == h) {
          host = HostEntry(
            name: current.name,
            hostAddress: h,
            remoteAddress: r,
            ownTailnet: current.ownTailnet,
            household: current.household,
            nodeName: current.nodeName,
          );
        }
      },
      saveOwnTailnet: (h, ownTailnet) async {
        host = HostEntry(
          name: host!.name,
          hostAddress: h,
          remoteAddress: host!.remoteAddress,
          ownTailnet: ownTailnet,
        );
      },
      isServiceReachable: (controlUrl) async {
        serviceProbes.add(controlUrl);
        return !silentServices.contains(controlUrl);
      },
      saveSupportInfo: (h, household, nodeName) async {
        supportSaved.add((h, household, nodeName));
        final current = host!;
        host = HostEntry(
          name: current.name,
          hostAddress: h,
          remoteAddress: current.remoteAddress,
          household: household.isEmpty ? current.household : household,
          nodeName: nodeName.isEmpty ? current.nodeName : nodeName,
        );
      },
      // The real tunnel is the phone. These tests inject the answer.
      // The test VM reports no on-device node, so the phone's fallback to
      // the private address opts in. A desktop test passes false (#3779).
      embeddedProxy: embeddedProxy ?? (_, {String host = ''}) async => null,
      hasOnDeviceNode: hasOnDeviceNode ?? true,
      warmEmbeddedTunnel:
          warmEmbeddedTunnel ??
          (upstream, {String host = ''}) async => warmed.add(upstream),
      forgetEmbeddedTunnel:
          forgetEmbeddedTunnel ?? ({String host = ''}) async => forgotten++,
      watchEmbeddedTunnel: watchEmbeddedTunnel ?? (_) {},
      backgroundProxy: (upstream, {String host = ''}) {
        backgroundStarts.add(upstream);
        return backgroundProxy?.call(upstream, host: host) ??
            Future.value(_runProxy);
      },
      stopBackgroundTunnel: () async => backgroundStops++,
      reconnectEmbeddedTunnel: reconnect ?? () async {},
      requirePause: requirePause ?? (h) async => pauses[h],
      pairDevice:
          pairDevice ??
          () async {
            pairCalls++;
            await pairGate?.future;
            final failure = pairFailure;
            if (failure != null) throw failure;
            return paired;
          },
      readPairing: (h) async => pairings[h],
      savePairing: (h, pairing) async => pairings[h] = pairing,
      clearPairing: (h) async => pairings.remove(h),
      readPause: (h) async => pauses[h],
      savePause: (h, pause) async => pauses[h] = pause,
      clearPause: (h) async => pauses.remove(h),
      enroll:
          enroll ??
          ({
            required String controlUrl,
            required String authKey,
            required String upstream,
            String host = '',
          }) async {
            final failure = enrollFailure;
            if (failure != null) throw failure;
            enrolled.add(
              StoredPairing(
                authKey: authKey,
                controlUrl: controlUrl,
                quarkAddress: upstream,
              ),
            );
          },
      nodeStatus: () async => node,
      now: () => clock(),
    );
    if (autoDispose) addTearDown(c.dispose);
    return c;
  }

  setUp(() {
    host = HostEntry(name: 'Home', hostAddress: _lan, remoteAddress: _remote);
    answering = {};
    probed = [];
    status = null;
    saved = [];
    supportSaved = [];
    pairings = {};
    pauses = {};
    pairCalls = 0;
    statusReads = 0;
    enrolled = [];
    warmed = [];
    node = const TunnelStatus(state: TunnelState.running);
    pairFailure = null;
    pairGate = null;
    forgotten = 0;
    enrollFailure = null;
    clock = DateTime.now;
    backgroundStarts = [];
    backgroundStops = 0;
    silentServices = {};
    serviceProbes = [];
    tooOld = {};
  });

  void connectedAtHome() {
    answering = {_lan};
    status = const RemoteAccessStatus(
      enabled: true,
      connected: true,
      remoteUrl: _remote,
    );
  }

  test('uses the home address when it answers', () async {
    answering = {_lan};
    final c = build();
    await c.check();
    expect(c.mode, ConnectionMode.local);
    expect(c.baseUrl, isNull);
    expect(probed, [_lan]);
  });

  test('falls back to the remote address when home is silent', () async {
    answering = {_remote};
    final c = build();
    await c.check();
    expect(c.mode, ConnectionMode.remote);
    expect(c.baseUrl, _remote);
    expect(probed, [_lan, _remote]);
  });

  test(
    'does not probe the private remote address without an on-device node',
    () async {
      answering = {_remote};
      final c = build(hasOnDeviceNode: false);
      await c.check();
      expect(c.mode, ConnectionMode.offline);
      expect(c.baseUrl, isNull);
      expect(probed, [_lan]);
    },
  );

  test('probes a proxy a desktop node says it can reach', () async {
    const proxy = 'http://127.0.0.1:9';
    answering = {proxy};
    final c = build(
      hasOnDeviceNode: false,
      embeddedProxy: (_, {String host = ''}) async => proxy,
    );
    await c.check();
    expect(c.mode, ConnectionMode.remote);
    expect(c.baseUrl, proxy);
    expect(probed, [_lan, proxy]);
  });

  test('uses the embedded proxy instead of the tailnet address', () async {
    const proxy = 'http://127.0.0.1:9';
    answering = {proxy};
    String? asked;
    final c = build(
      embeddedProxy: (upstream, {String host = ''}) async {
        asked = upstream;
        return proxy;
      },
    );
    await c.check();
    expect(asked, _remote);
    expect(c.mode, ConnectionMode.remote);
    expect(c.baseUrl, proxy);
    expect(probed, [_lan, proxy]);
    expect(saved, isEmpty);
  });

  test('is offline when neither address answers', () async {
    final c = build();
    await c.check();
    expect(c.mode, ConnectionMode.offline);
    expect(c.baseUrl, isNull);
  });

  test('is offline without trying a remote address it does not have', () async {
    host = HostEntry(name: 'Home', hostAddress: _lan);
    final c = build();
    await c.check();
    expect(c.mode, ConnectionMode.offline);
    expect(probed, [_lan]);
  });

  test('has no mode with no Quark configured', () async {
    host = null;
    final c = build();
    await c.check();
    expect(c.mode, isNull);
    expect(c.baseUrl, isNull);
  });

  test('a probe that throws counts as silent', () async {
    final c = build(probe: (_) async => throw Exception('refused'));
    await c.check();
    expect(c.mode, ConnectionMode.offline);
  });

  test('never sends a request to another Quark\'s remote address', () async {
    answering = {_remote};
    final c = build();
    await c.check();
    expect(c.baseUrl, _remote);
    host = HostEntry(name: 'Cabin', hostAddress: 'https://cabin.local');
    expect(c.baseUrl, isNull);
  });

  test('a check started later wins over one still probing', () async {
    final slow = Completer<bool>();
    var calls = 0;
    final c = build(
      probe: (address) {
        calls++;
        if (calls == 1) return slow.future;
        return Future.value(address == _lan);
      },
    );
    final first = c.check();
    await c.check();
    expect(c.mode, ConnectionMode.local);
    slow.complete(false);
    await first;
    expect(c.mode, ConnectionMode.local);
  });

  test('checks again when the active Quark changes', () async {
    const cabin = 'https://cabin.local';
    answering = {_lan, cabin};
    final hostChanges = ValueNotifier<String?>(_lan);
    addTearDown(hostChanges.dispose);
    final c = build(hostChanges: hostChanges);
    c.start();
    await pumpEventQueue();
    expect(c.mode, ConnectionMode.local);
    expect(probed, [_lan]);

    answering = {};
    host = HostEntry(name: 'Cabin', hostAddress: cabin);
    hostChanges.value = cabin;
    await pumpEventQueue();
    expect(probed, [_lan, cabin]);
    expect(c.mode, ConnectionMode.offline);
  });

  test('notifies only when the mode changes', () async {
    answering = {_lan};
    final c = build();
    var notified = 0;
    c.addListener(() => notified++);
    await c.check();
    await c.check();
    expect(notified, 1);
  });

  group('remote address', () {
    test('learns it from a connected Quark while home', () async {
      answering = {_lan};
      host = HostEntry(name: 'Home', hostAddress: _lan);
      status = const RemoteAccessStatus(
        enabled: true,
        connected: true,
        remoteUrl: _remote,
      );
      final warmed = <String>[];
      final c = build(
        warmEmbeddedTunnel: (upstream, {String host = ''}) async =>
            warmed.add(upstream),
      );
      await c.check();
      expect(saved, [(_lan, _remote)]);
      expect(warmed, [_remote]);
    });

    test('clears it once remote access is off', () async {
      answering = {_lan};
      status = const RemoteAccessStatus(enabled: false);
      final warmed = <String>[];
      final c = build(
        warmEmbeddedTunnel: (upstream, {String host = ''}) async =>
            warmed.add(upstream),
      );
      await c.check();
      expect(saved, [(_lan, null)]);
      expect(warmed, ['']);
    });

    test('keeps it while remote access is on but reconnecting', () async {
      answering = {_lan};
      status = const RemoteAccessStatus(enabled: true);
      pairings[_lan] = const StoredPairing(
        authKey: 'kept',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      final warmed = <String>[];
      final c = build(
        warmEmbeddedTunnel: (upstream, {String host = ''}) async =>
            warmed.add(upstream),
      );
      await c.check();
      expect(saved, isEmpty);
      expect(warmed, [_remote]);
    });

    test('leaves it alone without a session to ask with', () async {
      answering = {_lan};
      status = null;
      final c = build();
      await c.check();
      expect(saved, isEmpty);
    });

    test('does not save an address that has not changed', () async {
      answering = {_lan};
      status = const RemoteAccessStatus(
        enabled: true,
        connected: true,
        remoteUrl: _remote,
      );
      final c = build();
      await c.check();
      expect(saved, isEmpty);
    });

    test('is not asked for while on the remote address', () async {
      answering = {_remote};
      status = const RemoteAccessStatus(enabled: false);
      final c = build();
      await c.check();
      expect(saved, isEmpty);
    });
  });

  group('support ID (#4543)', () {
    test('learns the household and node name while home', () async {
      answering = {_lan};
      status = const RemoteAccessStatus(
        enabled: true,
        connected: true,
        remoteUrl: _remote,
        household: 'household-0123',
        nodeName: 'quark-abcd1234',
      );
      await build().check();
      expect(supportSaved, [(_lan, 'household-0123', 'quark-abcd1234')]);
      expect(host?.household, 'household-0123');
      expect(host?.nodeName, 'quark-abcd1234');
    });

    test('keeps it once remote access is off', () async {
      host = HostEntry(
        name: 'Home',
        hostAddress: _lan,
        remoteAddress: _remote,
        household: 'household-0123',
        nodeName: 'quark-abcd1234',
      );
      answering = {_lan};
      status = const RemoteAccessStatus(enabled: false);
      await build().check();
      expect(saved, [(_lan, null)]);
      expect(supportSaved, isEmpty);
      expect(host?.household, 'household-0123');
      expect(host?.nodeName, 'quark-abcd1234');
    });

    test('keeps it while the Quark is unreachable', () async {
      host = HostEntry(
        name: 'Home',
        hostAddress: _lan,
        remoteAddress: _remote,
        household: 'household-0123',
        nodeName: 'quark-abcd1234',
      );
      final c = build();
      await c.check();
      expect(c.mode, ConnectionMode.offline);
      expect(supportSaved, isEmpty);
      expect(host?.household, 'household-0123');
      expect(host?.nodeName, 'quark-abcd1234');
    });

    test('is replaced only by a new value', () async {
      host = HostEntry(
        name: 'Home',
        hostAddress: _lan,
        household: 'household-0123',
        nodeName: 'quark-abcd1234',
      );
      answering = {_lan};
      status = const RemoteAccessStatus(
        enabled: false,
        household: 'household-0123',
        nodeName: 'quark-abcd1234',
      );
      await build().check();
      expect(supportSaved, isEmpty);

      status = const RemoteAccessStatus(
        enabled: false,
        household: 'household-4567',
        nodeName: 'quark-abcd1234',
      );
      await build().check();
      expect(supportSaved, [(_lan, 'household-4567', 'quark-abcd1234')]);
      expect(host?.household, 'household-4567');
    });
  });

  group('rechecks', () {
    testWidgets('moves back home once the home address answers', (
      tester,
    ) async {
      answering = {_remote};
      final c = build(autoDispose: false);
      await c.check();
      expect(c.mode, ConnectionMode.remote);

      answering = {_lan, _remote};
      await tester.pump(
        ConnectionConfig.recheckInterval - const Duration(seconds: 1),
      );
      expect(c.mode, ConnectionMode.remote);
      await tester.pump(const Duration(seconds: 1));
      expect(c.mode, ConnectionMode.local);
      expect(c.baseUrl, isNull);
      c.dispose();
    });

    testWidgets('moves to the remote address after leaving home', (
      tester,
    ) async {
      answering = {_lan, _remote};
      final c = build(autoDispose: false);
      await c.check();
      expect(c.mode, ConnectionMode.local);

      answering = {_remote};
      await tester.pump(ConnectionConfig.recheckInterval);
      expect(c.mode, ConnectionMode.remote);
      expect(c.baseUrl, _remote);
      c.dispose();
    });

    testWidgets('backs off while offline, then recovers', (tester) async {
      final c = build(autoDispose: false);
      await c.check();
      expect(probed, hasLength(2));

      // The first retry waits the initial backoff; the next waits twice it.
      await tester.pump(ConnectionConfig.offlineBackoffInitial);
      expect(probed, hasLength(4));
      await tester.pump(ConnectionConfig.offlineBackoffInitial);
      expect(probed, hasLength(4));
      await tester.pump(ConnectionConfig.offlineBackoffInitial);
      expect(probed, hasLength(6));

      answering = {_lan};
      await tester.pump(ConnectionConfig.offlineBackoffInitial * 4);
      expect(c.mode, ConnectionMode.local);
      c.dispose();
    });

    testWidgets('a probe that never answers times out', (tester) async {
      final c = build(
        autoDispose: false,
        probe: (address) =>
            address == _remote ? Future.value(true) : Completer<bool>().future,
      );
      unawaited(c.check());
      await tester.pump(ConnectionConfig.lanProbeTimeout);
      await tester.pump();
      expect(c.mode, ConnectionMode.remote);
      c.dispose();
    });
  });

  group('remote access unavailable (#3884)', () {
    testWidgets('a proxy that says the Quark did not answer checks now, '
        'at most once per gap', (tester) async {
      var now = DateTime(2026, 11, 16);
      clock = () => now;
      answering = {_remote};
      final c = build(autoDispose: false)..start();
      await tester.pump();
      await tester.pump();
      expect(c.mode, ConnectionMode.remote);
      expect(appTunnel.onUnavailable, isNotNull);

      var before = probed.length;
      appTunnel.onUnavailable!();
      await tester.pump();
      expect(probed.length, before + 2, reason: 'home, then remote');

      // A screen of thumbnails fails at once; one check covers them all.
      before = probed.length;
      appTunnel.onUnavailable!();
      appTunnel.onUnavailable!();
      await tester.pump();
      expect(probed.length, before);

      now = now.add(ConnectionConfig.unavailableRecheckGap);
      answering = {};
      appTunnel.onUnavailable!();
      await tester.pump();
      expect(c.mode, ConnectionMode.offline);

      c.dispose();
      expect(appTunnel.onUnavailable, isNull);
    });

    testWidgets('is ignored on the home address', (tester) async {
      answering = {_lan};
      final c = build(autoDispose: false)..start();
      await tester.pump();
      await tester.pump();
      expect(c.mode, ConnectionMode.local);

      final before = probed.length;
      c.reportRemoteAccessUnavailable();
      await tester.pump();
      expect(probed.length, before);
      c.dispose();
    });
  });

  group('return to the app (#3882)', () {
    testWidgets('a page waits for the node, then for the check after it', (
      tester,
    ) async {
      answering = {_remote};
      void Function(Future<void> reconnected)? onResume;
      final c = build(
        autoDispose: false,
        watchEmbeddedTunnel: (callback) => onResume = callback,
      )..start();
      await tester.pump();
      await tester.pump();
      expect(c.mode, ConnectionMode.remote);
      expect(
        appTunnel.healthProbe,
        isNotNull,
        reason: 'the node probes with it',
      );

      var settled = false;
      unawaited(c.whenResumed().then((_) => settled = true));
      await tester.pump();
      expect(settled, isTrue, reason: 'nothing to wait for');

      final node = Completer<void>();
      final before = probed.length;
      onResume!(node.future);
      settled = false;
      unawaited(c.whenResumed().then((_) => settled = true));
      await tester.pump();
      expect(settled, isFalse, reason: 'the node is still being checked');
      expect(probed.length, before, reason: 'no check before the node is back');

      node.complete();
      await tester.pump();
      await tester.pump();
      expect(settled, isTrue);
      expect(probed.length, before + 2, reason: 'home, then remote');
      expect(c.mode, ConnectionMode.remote);

      c.dispose();
      expect(appTunnel.healthProbe, isNull);
    });

    testWidgets('a node that never comes back holds a page only so long', (
      tester,
    ) async {
      void Function(Future<void> reconnected)? onResume;
      final c = build(
        autoDispose: false,
        watchEmbeddedTunnel: (callback) => onResume = callback,
      )..start();
      await tester.pump();
      await tester.pump();

      onResume!(Completer<void>().future);
      var settled = false;
      unawaited(c.whenResumed().then((_) => settled = true));
      await tester.pump(
        ConnectionConfig.resumeSettleTimeout - const Duration(seconds: 1),
      );
      expect(settled, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(settled, isTrue);
      c.dispose();
    });
  });

  group('whenSettled (#5564)', () {
    testWidgets('waits for the first check, and for a new Quark\'s', (
      tester,
    ) async {
      var gate = Completer<bool>();
      final hosts = ChangeNotifier();
      final c = build(
        autoDispose: false,
        hostChanges: hosts,
        probe: (_) => gate.future,
      );
      var settled = 0;
      void wait() => unawaited(c.whenSettled().then((_) => settled++));

      wait();
      await tester.pump();
      expect(settled, 1, reason: 'not started, so nothing to wait for');

      c.start();
      wait();
      await tester.pump();
      expect(settled, 1);
      gate.complete(true);
      await tester.pump();
      expect(settled, 2);
      expect(c.mode, ConnectionMode.local);

      gate = Completer<bool>();
      hosts.notifyListeners();
      wait();
      await tester.pump();
      expect(settled, 2, reason: 'the mode is still the last Quark\'s');
      gate.complete(true);
      await tester.pump();
      expect(settled, 3);
      c.dispose();
    });

    testWidgets('gives up after the timeout', (tester) async {
      final c = build(
        autoDispose: false,
        embeddedProxy: (_, {String host = ''}) => Completer<String?>().future,
      )..start();
      var settled = false;
      unawaited(c.whenSettled().then((_) => settled = true));
      await tester.pump(
        ConnectionConfig.resumeSettleTimeout - const Duration(seconds: 1),
      );
      expect(settled, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(settled, isTrue);
      c.dispose();
    });
  });

  group('automatic pairing', () {
    test('pairs a signed-in phone at home when nothing is stored', () async {
      connectedAtHome();
      host = HostEntry(name: 'Home', hostAddress: _lan);
      final c = build();
      await c.check();
      expect(pairCalls, 1);
      expect(pairings[_lan]?.authKey, 'key');
      expect(pairings[_lan]?.controlUrl, paired.controlUrl);
      expect(pairings[_lan]?.quarkAddress, _remote);
      expect(enrolled, hasLength(1));
      expect(enrolled.single.authKey, 'key');
      expect(warmed, [_remote]);
      expect(c.pairingError, isNull);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
      expect(c.remoteAccessOnThisPhone, isTrue);
    });

    test('does not pair when this phone already has a key', () async {
      connectedAtHome();
      pairings[_lan] = const StoredPairing(
        authKey: 'kept',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      final c = build();
      await c.check();
      expect(pairCalls, 0);
      expect(enrolled, isEmpty);
      expect(pairings[_lan]?.authKey, 'kept');
      expect(warmed, [_remote]);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
    });

    test('keeps a pairing where the app has no node of its own', () async {
      connectedAtHome();
      node = null;
      pairings[_lan] = const StoredPairing(
        authKey: 'kept',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      final c = build();
      await c.check();
      expect(pairCalls, 0);
      expect(pairings[_lan]?.authKey, 'kept');
    });

    test('does not pair away from home', () async {
      answering = {_remote};
      status = const RemoteAccessStatus(
        enabled: true,
        connected: true,
        remoteUrl: _remote,
      );
      final c = build();
      await c.check();
      expect(c.mode, ConnectionMode.remote);
      expect(pairCalls, 0);
      expect(pairings, isEmpty);
    });

    test('does not pair when remote access is still connecting', () async {
      answering = {_lan};
      status = const RemoteAccessStatus(enabled: true);
      final c = build();
      await c.check();
      expect(pairCalls, 0);
      expect(warmed, isEmpty);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.settingUp);
      expect(c.phoneRemoteAccessDetail, Errors.quarkRemoteAccessNotConnected);
      expect(c.pairingError, isNull);
    });

    test('says remote access is off on the Quark', () async {
      answering = {_lan};
      status = const RemoteAccessStatus(enabled: false);
      final c = build();
      await c.check();
      expect(pairCalls, 0);
      expect(warmed, ['']);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.notSetUp);
      expect(c.phoneRemoteAccessDetail, Errors.quarkRemoteAccessOff);
      expect(c.remoteAccessOnThisPhone, isFalse);
    });

    test('does not pair without a session', () async {
      answering = {_lan};
      status = null;
      final c = build();
      await c.check();
      expect(pairCalls, 0);
      expect(statusReads, 1);
    });

    test('a 409 says so and tries again on the next check', () async {
      connectedAtHome();
      pairFailure = const ApiException(409, 'off');
      final c = build();
      await c.check();
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.notWorking);
      expect(c.pairingError, Errors.quarkRefusedThisPhone);
      await c.check();
      expect(pairCalls, 2);
      expect(pairings, isEmpty);

      pairFailure = null;
      await c.check();
      expect(pairCalls, 3);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
      expect(c.pairingError, isNull);
    });

    testWidgets('a 503 retries after the status poll interval', (tester) async {
      connectedAtHome();
      pairFailure = const ApiException(503, 'connecting');
      final c = build(autoDispose: false);
      await c.check();
      expect(pairCalls, 1);
      await tester.pump(
        RemoteAccessConfig.statusPollInterval - const Duration(seconds: 1),
      );
      expect(pairCalls, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(pairCalls, 2);
      expect(c.pairingError, isNull);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.settingUp);
      expect(c.phoneRemoteAccessDetail, Errors.quarkRemoteAccessNotConnected);
      c.dispose();
    });

    test('any other failure is shown through Errors', () async {
      connectedAtHome();
      const failure = ApiException(500, 'boom');
      pairFailure = failure;
      final c = build();
      await c.check();
      expect(pairCalls, 1);
      expect(
        c.pairingError,
        Errors.message(failure, 'set up remote access on this phone'),
      );
      expect(pairings, isEmpty);
    });

    test('a rejected key pairs again at once while at home', () async {
      connectedAtHome();
      pairings[_lan] = const StoredPairing(
        authKey: 'expired',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      node = const TunnelStatus(state: TunnelState.needsLogin);
      final c = build();
      await c.check();
      expect(pairCalls, 1);
      expect(enrolled.single.authKey, 'key');
      expect(pairings[_lan]?.authKey, 'key');
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
    });

    test('a rejected key that cannot pair again says why', () async {
      connectedAtHome();
      pairings[_lan] = const StoredPairing(
        authKey: 'expired',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      node = const TunnelStatus(state: TunnelState.needsLogin);
      pairFailure = const ApiException(409, 'no household');
      final c = build();
      await c.check();
      expect(pairings.containsKey(_lan), isFalse);
      expect(c.pairingError, Errors.quarkRefusedThisPhone);
    });

    test(
      'a stored pairing whose node is not running is replaced at home',
      () async {
        connectedAtHome();
        pairings[_lan] = const StoredPairing(
          authKey: 'stale',
          controlUrl: 'https://control.example',
          quarkAddress: _remote,
        );
        node = const TunnelStatus(
          state: TunnelState.stopped,
          error: 'no state',
        );
        final c = build();
        await c.check();
        expect(pairCalls, 1);
        expect(enrolled, hasLength(1));
        expect(pairings[_lan]?.authKey, 'key');
        expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
      },
    );

    test(
      'a pairing from before the Quark re-enrolled pairs again at home (#3612)',
      () async {
        connectedAtHome();
        // Switching remote access off and on enrolls the Quark afresh: it
        // gets a new address, and this phone's node is left on the old one,
        // still reporting Running.
        pairings[_lan] = const StoredPairing(
          authKey: 'old',
          controlUrl: 'https://control.example',
          quarkAddress: 'http://100.64.0.3:80',
        );
        final c = build();
        await c.check();
        expect(pairCalls, 1);
        expect(pairings[_lan]?.authKey, 'key');
        expect(pairings[_lan]?.quarkAddress, _remote);
        expect(enrolled.single.quarkAddress, _remote);
        expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
      },
    );

    test('a Quark switched off and on while the phone is away pairs it on the '
        'first check at home (#3612)', () async {
      // Away, never paired: the phone says to finish at home and its switch
      // reads off.
      status = const RemoteAccessStatus(
        enabled: true,
        connected: true,
        remoteUrl: _remote,
      );
      final c = build();
      await c.check();
      expect(c.mode, ConnectionMode.offline);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.notSetUp);
      expect(c.remoteAccessOnThisPhone, isFalse);
      expect(c.offlineReason, Errors.finishRemoteAccessAtHome);
      expect(pairCalls, 0);

      answering = {_lan};
      await c.check();
      expect(pairCalls, 1);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
      expect(c.remoteAccessOnThisPhone, isTrue);
    });

    test(
      'a node that does not start keeps no pairing and the next check pairs',
      () async {
        connectedAtHome();
        enrollFailure = StateError('embedded tunnel did not start');
        final c = build();
        await c.check();
        expect(pairCalls, 1);
        expect(pairings, isEmpty);
        expect(warmed, ['']);
        expect(c.phoneRemoteAccess, PhoneRemoteAccess.notWorking);
        expect(c.pairingError, Errors.phoneRemoteAccessDidNotStart);

        enrollFailure = null;
        await c.check();
        expect(pairCalls, 2);
        expect(pairings[_lan]?.authKey, 'key');
        expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
        expect(c.pairingError, isNull);
      },
    );

    test('away from home with no pairing says to finish at home', () async {
      final c = build();
      await c.check();
      expect(c.mode, ConnectionMode.offline);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.notSetUp);
      expect(c.offlineReason, Errors.finishRemoteAccessAtHome);
      expect(c.phoneRemoteAccessDetail, Errors.finishRemoteAccessAtHome);
      expect(c.remoteAccessOnThisPhone, isFalse);
    });

    test('away from home with a pairing keeps the general reason', () async {
      pairings[_lan] = const StoredPairing(
        authKey: 'kept',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      final c = build(autoDispose: false);
      c.start();
      await pumpEventQueue();
      expect(c.mode, ConnectionMode.offline);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
      expect(c.offlineReason, isNull);
      expect(c.remoteAccessOnThisPhone, isTrue);
      c.dispose();
    });

    test('a paused phone does not say to finish at home', () async {
      final c = build();
      await c.pause(DevicePauseChoice.untilManual);
      await c.check();
      expect(c.offlineReason, isNull);
      expect(c.phoneRemoteAccessDetail, isNull);
    });
  });

  group('diagnostics (#3613)', () {
    test('records what the Quark said and a successful pairing', () async {
      connectedAtHome();
      host = HostEntry(name: 'Home', hostAddress: _lan);
      final at = DateTime.utc(2026, 12, 14, 9, 41);
      clock = () => at;
      final c = build();
      await c.check();
      expect(c.quarkStatus?.connected, isTrue);
      expect(c.quarkStatusAt, at);
      expect(c.lastPairing, PairingOutcome.paired);
      expect(c.lastPairingAt, at);
      expect(c.rePairOnHold, isFalse);
    });

    test('names a 409 and a 503 as the Quark refusing or connecting', () async {
      connectedAtHome();
      pairFailure = const ApiException(409, 'no household');
      final c = build();
      await c.check();
      expect(c.lastPairing, PairingOutcome.quarkRefused);

      pairFailure = const ApiException(503, 'connecting');
      await c.check();
      expect(c.lastPairing, PairingOutcome.quarkStillConnecting);
    });

    test('says the phone waited for a Quark that is not connected', () async {
      answering = {_lan};
      status = const RemoteAccessStatus(enabled: true, remoteUrl: _remote);
      final c = build();
      await c.check();
      expect(pairCalls, 0);
      expect(c.lastPairing, PairingOutcome.quarkNotConnected);
    });

    test('a node that did not start is recorded with its time', () async {
      connectedAtHome();
      enrollFailure = StateError('no tun');
      final c = build();
      await c.check();
      expect(c.lastPairing, PairingOutcome.nodeDidNotStart);
      expect(c.nodeFailedAt, isNotNull);
    });

    test('a rejected key that cannot pair again is on hold', () async {
      connectedAtHome();
      pairings[_lan] = const StoredPairing(
        authKey: 'expired',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      node = const TunnelStatus(state: TunnelState.needsLogin);
      pairFailure = const ApiException(409, 'no household');
      final c = build();
      await c.check();
      expect(c.rePairOnHold, isTrue);
      expect(c.nodeState, PhoneNodeState.needsSignIn);
      expect(c.nodeFailedAt, isNotNull);

      pairFailure = null;
      node = const TunnelStatus(state: TunnelState.running);
      await c.check();
      expect(c.rePairOnHold, isFalse);
      expect(c.lastPairing, PairingOutcome.paired);
    });

    test('a running node reads as connected', () async {
      connectedAtHome();
      pairings[_lan] = const StoredPairing(
        authKey: 'kept',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      final c = build();
      await c.check();
      expect(c.nodeState, PhoneNodeState.connected);
      expect(c.nodeConnectedAt, isNotNull);
    });

    test('Test connection checks home and remote without moving', () async {
      answering = {_lan, _remote};
      final c = build();
      await c.check();
      expect(c.mode, ConnectionMode.local);
      probed.clear();

      final result = await c.testConnection();
      expect(result.home, isTrue);
      expect(result.remote, isTrue);
      expect(probed, [_lan, _remote]);
      expect(c.lastTest, same(result));
      expect(c.isTesting, isFalse);
      expect(c.mode, ConnectionMode.local);
      expect(c.nodeState, PhoneNodeState.connected);
    });

    test('Test connection skips the remote check while paused', () async {
      final c = build();
      await c.pause(DevicePauseChoice.untilManual);
      probed.clear();
      final result = await c.testConnection();
      expect(result.home, isFalse);
      expect(result.remote, isNull);
      expect(probed, [_lan]);
    });

    test('Test connection skips the remote check with no address', () async {
      host = HostEntry(name: 'Home', hostAddress: _lan);
      final c = build();
      final result = await c.testConnection();
      expect(result.remote, isNull);
    });

    test('a new Quark forgets what was learned about the last', () async {
      connectedAtHome();
      final hostChanges = ValueNotifier<String?>(_lan);
      addTearDown(hostChanges.dispose);
      final c = build(hostChanges: hostChanges)..start();
      await pumpEventQueue();
      expect(c.quarkStatus, isNotNull);
      host = HostEntry(name: 'Other', hostAddress: 'https://other.local');
      answering = {};
      hostChanges.value = 'https://other.local';
      await pumpEventQueue();
      expect(c.quarkStatus, isNull);
      expect(c.lastPairing, isNull);
    });
  });

  group('pause', () {
    for (final choice in DevicePauseChoice.values) {
      test('pausing for ${choice.name} stops only this phone', () async {
        final c = build();
        await c.pause(choice);
        expect(c.remoteAccessPaused, isTrue);
        expect(c.pauseChoice, choice);
        expect(pauses[_lan]?.choice, choice);
        expect(warmed, ['']);
        expect(pairCalls, 0);
        expect(statusReads, 0);
      });
    }

    test('an hour pause stores when it ends', () async {
      final start = DateTime.utc(2026, 1, 1, 12);
      clock = () => start;
      final c = build();
      await c.pause(DevicePauseChoice.hour);
      expect(pauses[_lan]?.until, start.add(const Duration(hours: 1)));
    });

    testWidgets('an hour pause ends on its own', (tester) async {
      final c = build(autoDispose: false);
      await c.pause(DevicePauseChoice.hour);
      expect(c.remoteAccessPaused, isTrue);
      await tester.pump(const Duration(hours: 1));
      expect(c.remoteAccessPaused, isFalse);
      expect(pauses.containsKey(_lan), isFalse);
      c.dispose();
    });

    test('an until-home pause clears once the phone is home again', () async {
      final c = build();
      await c.pause(DevicePauseChoice.untilHome);

      answering = {_lan};
      await c.check();
      expect(c.remoteAccessPaused, isTrue);

      answering = {};
      await c.check();
      expect(c.remoteAccessPaused, isTrue);
      expect(c.mode, ConnectionMode.offline);

      answering = {_lan};
      await c.check();
      expect(c.remoteAccessPaused, isFalse);
      expect(pauses.containsKey(_lan), isFalse);
      expect(c.mode, ConnectionMode.local);
    });

    test('a pause is still there after a restart', () async {
      final c = build(autoDispose: false);
      await c.pause(DevicePauseChoice.untilManual);
      c.dispose();

      final restarted = build(autoDispose: false);
      restarted.start();
      await pumpEventQueue();
      expect(restarted.remoteAccessPaused, isTrue);
      expect(restarted.pauseChoice, DevicePauseChoice.untilManual);
      restarted.dispose();
    });

    test('an hour pause that already ended is dropped on startup', () async {
      var time = DateTime.utc(2026, 1, 1);
      clock = () => time;
      final c = build(autoDispose: false);
      await c.pause(DevicePauseChoice.hour);
      c.dispose();

      time = time.add(const Duration(hours: 1));
      final restarted = build(autoDispose: false);
      restarted.start();
      await pumpEventQueue();
      expect(restarted.remoteAccessPaused, isFalse);
      expect(pauses.containsKey(_lan), isFalse);
      restarted.dispose();
    });
  });

  group('signing out (#3785)', () {
    test('forgets the node and this Quark\'s pairing', () async {
      connectedAtHome();
      pairings['https://other.local'] = const StoredPairing(
        authKey: 'other',
        controlUrl: 'https://control.example',
        quarkAddress: _remote,
      );
      final c = build();
      await c.check();
      expect(pairings.containsKey(_lan), isTrue);

      await c.forgetDevice();
      expect(forgotten, 1);
      expect(pairings.containsKey(_lan), isFalse);
      expect(pairings.containsKey('https://other.local'), isTrue);
    });

    test('the next account to sign in pairs for itself', () async {
      connectedAtHome();
      final c = build();
      await c.check();
      expect(pairCalls, 1);

      // Signed out: no session, so the check reads no status and asks for
      // no key.
      final signedIn = status;
      status = null;
      await c.forgetDevice();
      await c.check();
      expect(pairCalls, 1);
      expect(pairings.containsKey(_lan), isFalse);

      status = signedIn;
      await c.check();
      expect(pairCalls, 2);
      expect(enrolled, hasLength(2));
      expect(pairings.containsKey(_lan), isTrue);
    });

    test('a check still pairing when it lands does not save its key', () async {
      connectedAtHome();
      pairGate = Completer<void>();
      final c = build();
      final pending = c.check();
      await pumpEventQueue();
      expect(pairCalls, 1);

      await c.forgetDevice();
      pairGate!.complete();
      await pending;
      expect(pairings.containsKey(_lan), isFalse);
      expect(enrolled, isEmpty);
    });

    test('leaves the remote address once forgotten', () async {
      answering = {_remote};
      final c = build();
      await c.check();
      expect(c.mode, ConnectionMode.remote);

      await c.forgetDevice();
      expect(c.mode, ConnectionMode.offline);
      expect(c.baseUrl, isNull);
    });
  });

  group('multiple Quarks (#3784)', () {
    test(
      'switching active Quark stops the running node before checking',
      () async {
        const cabin = 'https://cabin.local';
        final events = <String>[];
        answering = {_lan};
        final hostChanges = ValueNotifier<String?>(_lan);
        addTearDown(hostChanges.dispose);
        final c = build(
          hostChanges: hostChanges,
          probe: (address) async {
            events.add('probe:$address');
            return answering.contains(address);
          },
          warmEmbeddedTunnel: (upstream, {String host = ''}) async {
            events.add('warm:$host:$upstream');
          },
        );
        c.start();
        await pumpEventQueue();
        expect(c.mode, ConnectionMode.local);

        events.clear();
        answering = {};
        host = HostEntry(name: 'Cabin', hostAddress: cabin);
        hostChanges.value = cabin;
        await pumpEventQueue();

        expect(events.first, 'warm::');
        expect(events, contains('probe:$cabin'));
        expect(c.mode, ConnectionMode.offline);
      },
    );

    test(
      'passes active Quark host to enroll, warm, proxy, and forget',
      () async {
        const cabin = 'https://cabin.local';
        const cabinRemote = 'http://100.64.0.99:80';
        const proxyHome = 'http://127.0.0.1:41001';
        const proxyCabin = 'http://127.0.0.1:41002';

        final enrollHosts = <(String host, String upstream)>[];
        final warmCalls = <(String host, String upstream)>[];
        final proxyCalls = <(String host, String upstream)>[];
        final forgetHosts = <String>[];
        var nextPair = paired;

        final hostChanges = ValueNotifier<String?>(_lan);
        addTearDown(hostChanges.dispose);
        final c = build(
          hostChanges: hostChanges,
          pairDevice: () async => nextPair,
          enroll:
              ({
                required String controlUrl,
                required String authKey,
                required String upstream,
                String host = '',
              }) async {
                enrollHosts.add((host, upstream));
              },
          warmEmbeddedTunnel: (upstream, {String host = ''}) async {
            warmCalls.add((host, upstream));
          },
          embeddedProxy: (upstream, {String host = ''}) async {
            proxyCalls.add((host, upstream));
            return host == cabin ? proxyCabin : proxyHome;
          },
          forgetEmbeddedTunnel: ({String host = ''}) async {
            forgetHosts.add(host);
          },
        );

        // Pair Home.
        connectedAtHome();
        host = HostEntry(name: 'Home', hostAddress: _lan);
        c.start();
        await pumpEventQueue();
        expect(enrollHosts, [(_lan, _remote)]);
        expect(warmCalls.last, (_lan, _remote));

        // Pair Cabin.
        nextPair = const PairedDevice(
          authKey: 'cabin-key',
          controlUrl: 'https://control-cabin.example',
          quarkAddress: cabinRemote,
        );
        status = const RemoteAccessStatus(
          enabled: true,
          connected: true,
          remoteUrl: cabinRemote,
        );
        answering = {cabin};
        host = HostEntry(name: 'Cabin', hostAddress: cabin);
        hostChanges.value = cabin;
        await pumpEventQueue();
        expect(enrollHosts, [(_lan, _remote), (cabin, cabinRemote)]);
        expect(warmCalls.last, (cabin, cabinRemote));

        // Leave home and reach Cabin through Cabin's proxy, then switch to Home.
        answering = {proxyCabin, proxyHome};
        await c.check();
        expect(proxyCalls.last, (cabin, cabinRemote));
        expect(c.baseUrl, proxyCabin);

        host = HostEntry(
          name: 'Home',
          hostAddress: _lan,
          remoteAddress: _remote,
        );
        hostChanges.value = _lan;
        await pumpEventQueue();
        expect(proxyCalls.last, (_lan, _remote));
        expect(c.baseUrl, proxyHome);

        // Forgetting Home only passes Home and preserves Cabin's pairing.
        await c.forgetDevice();
        expect(forgetHosts, [_lan]);
        expect(pairings.containsKey(_lan), isFalse);
        expect(pairings.containsKey(cabin), isTrue);
      },
    );
  });

  for (final platform in TargetPlatformVariant.desktop().values) {
    group('${platform.name} desktop with an on-device node (#4097)', () {
      test('pairs at home, switches to proxy, recovers home, self-heals, '
          'pauses/resumes, and forgets on sign-out', () async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        const proxy = 'http://127.0.0.1:42001';

        // Start at home and pair.
        connectedAtHome();
        host = HostEntry(name: 'Home', hostAddress: _lan);
        final c = build(
          hasOnDeviceNode: true,
          embeddedProxy: (_, {String host = ''}) async => proxy,
        );
        await c.check();
        expect(c.mode, ConnectionMode.local);
        expect(pairCalls, 1);
        expect(enrolled, hasLength(1));
        expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
        expect(c.remoteAccessOnThisPhone, isTrue);

        // Leave home: probes embedded proxy and moves to remote.
        answering = {proxy};
        await c.check();
        expect(c.mode, ConnectionMode.remote);
        expect(c.baseUrl, proxy);

        // Pause remote access while away: goes offline and stops node.
        await c.pause(DevicePauseChoice.untilManual);
        expect(c.remoteAccessPaused, isTrue);
        expect(c.mode, ConnectionMode.offline);
        expect(warmed.last, '');

        // Resume: warms node and reaches remote proxy again.
        await c.resumeRemoteAccess();
        expect(c.remoteAccessPaused, isFalse);
        expect(c.mode, ConnectionMode.remote);
        expect(c.baseUrl, proxy);

        // Return home: switches back to local LAN address.
        answering = {_lan, proxy};
        await c.check();
        expect(c.mode, ConnectionMode.local);
        expect(c.baseUrl, isNull);

        // NeedsLogin self-heals on next check at home.
        node = const TunnelStatus(state: TunnelState.needsLogin);
        await c.check();
        expect(pairCalls, 2);
        expect(enrolled, hasLength(2));
        expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);

        // Sign out forgets pairing and stops node.
        await c.forgetDevice();
        expect(forgotten, 1);
        expect(pairings.containsKey(_lan), isFalse);
        expect(c.phoneRemoteAccess, PhoneRemoteAccess.notSetUp);
      });

      test('uses "this computer" wording in pairing errors', () async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        connectedAtHome();
        pairFailure = const ApiException(409, 'no household');
        final refused = build(hasOnDeviceNode: true);
        await refused.check();
        expect(refused.pairingError, contains('this computer'));
        expect(refused.pairingError, isNot(contains('this phone')));

        pairFailure = null;
        enrollFailure = StateError('did not start');
        final failedStart = build(hasOnDeviceNode: true);
        await failedStart.check();
        expect(failedStart.pairingError, contains('this computer'));
        expect(failedStart.pairingError, isNot(contains('this phone')));
      });
    });
  }

  group('for a background run (#5566)', () {
    test('at home it stays on the home address', () async {
      answering = {_lan, _runProxy};
      final c = build();

      await c.connectForRun();

      expect(c.mode, ConnectionMode.local);
      expect(c.baseUrl, isNull);
      expect(backgroundStarts, isEmpty);
      await c.endRun();
      expect(backgroundStops, 0);
    });

    test('away it connects over remote access and ends with the run', () async {
      answering = {_runProxy};
      final c = build();

      await c.connectForRun();

      expect(probed, [_lan, _runProxy]);
      expect(backgroundStarts, [_remote]);
      expect(c.baseUrl, _runProxy);
      expect(backgroundStops, 0);

      await Future.wait([c.endRun(), c.endRun()]);
      expect(backgroundStops, 1);
      // A request still going must not start over at the home address.
      expect(c.baseUrl, _runProxy);
      expect(pairCalls, 0);
      expect(warmed, isEmpty);
    });

    test('a slow first answer is asked for again', () async {
      var asked = 0;
      final c = build(
        probe: (address) async => address == _runProxy && ++asked == 3,
      );

      await c.connectForRun();

      expect(c.mode, ConnectionMode.remote);
      expect(asked, 3);
    });

    test('out of reach either way it stops at once', () async {
      final c = build();

      await c.connectForRun();

      expect(c.mode, ConnectionMode.offline);
      expect(
        probed.where((address) => address == _runProxy),
        hasLength(ConnectionConfig.runRemoteProbeAttempts),
      );
      expect(backgroundStops, 1);
    });

    test('a phone that never paired has no remote connection', () async {
      final c = build(backgroundProxy: (_, {String host = ''}) async => null);

      await c.connectForRun();

      expect(c.mode, ConnectionMode.offline);
      expect(probed, [_lan]);
    });

    test('a connection that fails to start leaves the run at home', () async {
      final c = build(
        backgroundProxy: (_, {String host = ''}) async => throw StateError('x'),
      );

      await c.connectForRun();

      expect(c.mode, ConnectionMode.offline);
      expect(backgroundStops, 1);
    });

    for (final (name, pause) in [
      ('until turned on', StoredPause(choice: DevicePauseChoice.untilManual)),
      ('until home', StoredPause(choice: DevicePauseChoice.untilHome)),
      (
        'for an hour',
        StoredPause(
          choice: DevicePauseChoice.hour,
          until: DateTime.now().add(const Duration(minutes: 30)),
        ),
      ),
    ]) {
      test('paused $name it does not connect', () async {
        answering = {_runProxy};
        pauses[_lan] = pause;
        final c = build();

        await c.connectForRun();

        expect(c.mode, ConnectionMode.offline);
        expect(backgroundStarts, isEmpty);
        expect(pauses[_lan], pause);
      });
    }

    test('a pause that ran out does not hold it back', () async {
      answering = {_runProxy};
      pauses[_lan] = StoredPause(
        choice: DevicePauseChoice.hour,
        until: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      final c = build();

      await c.connectForRun();

      expect(c.mode, ConnectionMode.remote);
    });

    test('a pause the phone will not let it read counts as one', () async {
      answering = {_runProxy};
      final c = build(requirePause: (_) async => throw StateError('locked'));

      await c.connectForRun();

      expect(backgroundStarts, isEmpty);
      expect(c.mode, ConnectionMode.offline);
    });

    test('ending it while it connects stops the connection', () async {
      answering = {_runProxy};
      final proxy = Completer<String?>();
      final c = build(backgroundProxy: (_, {String host = ''}) => proxy.future);

      final connecting = c.connectForRun();
      await pumpEventQueue();
      expect(backgroundStarts, [_remote]);
      await c.endRun();
      expect(backgroundStops, 1);
      proxy.complete(_runProxy);
      await connecting;

      expect(c.mode, ConnectionMode.offline);
      expect(probed, isNot(contains(_runProxy)));
    });

    test('with the app in memory it uses the app\'s own connection', () async {
      answering = {_lan};
      var reconnects = 0;
      final c = build(
        embeddedProxy: (_, {String host = ''}) async => _remote,
        reconnect: () async => reconnects++,
      )..start();
      await c.whenSettled();
      expect(c.mode, ConnectionMode.local);

      answering = {_remote};
      await c.connectForRun();
      expect(c.mode, ConnectionMode.remote);
      expect(c.baseUrl, _remote);
      expect(reconnects, 1);

      await c.endRun();
      expect(backgroundStarts, isEmpty);
      expect(backgroundStops, 0);
      expect(c.mode, ConnectionMode.remote);
    });
  });

  group('connection service (#5660)', () {
    const oldService = 'https://old.example';
    const newService = 'https://control.example';
    const direct = 'https://100.64.0.7:443';

    const oldPairing = StoredPairing(
      authKey: 'old',
      controlUrl: oldService,
      quarkAddress: _remote,
    );
    const moved = RemoteAccessStatus(
      enabled: true,
      connected: true,
      remoteUrl: _remote,
      mode: RemoteAccessMode.customHeadscale,
      controlUrl: newService,
    );
    const ownNetwork = RemoteAccessStatus(
      enabled: true,
      connected: true,
      remoteUrl: direct,
      mode: RemoteAccessMode.customTailnet,
      controlUrl: 'https://controlplane.example',
    );
    HostEntry onOwnNetwork([String remote = direct]) => HostEntry(
      name: 'Home',
      hostAddress: _lan,
      remoteAddress: remote,
      ownTailnet: true,
    );

    test('at home a new one pairs again on the same address', () async {
      answering = {_lan};
      status = moved;
      pairings[_lan] = oldPairing;
      final c = build();
      await c.check();
      expect(enrolled.single.controlUrl, newService);
      expect(pairings[_lan]!.controlUrl, newService);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
    });

    test(
      'the same one, or a Quark too old to say, keeps the pairing',
      () async {
        answering = {_lan};
        pairings[_lan] = oldPairing;
        final c = build();
        for (final controlUrl in [oldService, null]) {
          status = RemoteAccessStatus(
            enabled: true,
            connected: true,
            remoteUrl: _remote,
            controlUrl: controlUrl,
          );
          await c.check();
        }
        expect(pairCalls, 0);
        expect(pairings[_lan], oldPairing);
      },
    );

    test(
      'away it is only offered, then pairs over the old connection',
      () async {
        answering = {_remote};
        status = moved;
        pairings[_lan] = oldPairing;
        final c = build();
        await c.check();
        expect(c.mode, ConnectionMode.remote);
        expect(c.remoteAccessUpdateReady, isTrue);
        expect(pairCalls, 0);

        expect(await c.updateRemoteAccess(), isNull);
        expect(pairings[_lan]!.controlUrl, newService);
        expect(c.remoteAccessUpdateReady, isFalse);
        expect(c.mode, ConnectionMode.remote);
      },
    );

    test('away nothing is offered while the service is the same', () async {
      answering = {_remote};
      status = moved;
      pairings[_lan] = const StoredPairing(
        authKey: 'key',
        controlUrl: newService,
        quarkAddress: _remote,
      );
      final c = build();
      await c.check();
      expect(c.remoteAccessUpdateReady, isFalse);
      expect(await c.updateRemoteAccess(), isNull);
      expect(pairCalls, 0);
    });

    test('an update that fails keeps the old pairing and says why', () async {
      answering = {_remote};
      status = moved;
      pairings[_lan] = oldPairing;
      enrollFailure = StateError('no');
      final c = build();
      await c.check();
      expect(
        await c.updateRemoteAccess(),
        Errors.deviceRemoteAccessDidNotStart(),
      );
      expect(pairings[_lan], oldPairing);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
      expect(c.mode, ConnectionMode.remote);
      expect(c.remoteAccessUpdateReady, isTrue);
    });

    test('a check during an update does not cancel it', () async {
      answering = {_remote};
      status = moved;
      pairings[_lan] = oldPairing;
      pairGate = Completer<void>();
      final c = build();
      await c.check();
      final update = c.updateRemoteAccess();
      await pumpEventQueue();
      await c.check();
      expect(c.isUpdatingRemoteAccess, isTrue);
      pairGate!.complete();
      expect(await update, isNull);
      expect(pairings[_lan]!.controlUrl, newService);
    });

    test('a service silent for several checks is reported, once', () async {
      pairings[_lan] = oldPairing;
      silentServices = {oldService};
      final c = build();
      for (var i = 1; i <= ConnectionConfig.serviceUnreachableChecks; i++) {
        expect(c.connectionServiceUnreachable, isFalse);
        await c.check();
        await pumpEventQueue();
      }
      expect(c.connectionServiceUnreachable, isTrue);

      silentServices = {};
      await c.check();
      await pumpEventQueue();
      expect(c.connectionServiceUnreachable, isFalse);
    });

    test('a Quark too old for the app says so until it is updated', () async {
      for (final address in [_lan, _remote]) {
        host = HostEntry(name: 'Q', hostAddress: _lan, remoteAddress: _remote);
        answering = {};
        tooOld = {address};
        final c = build();
        await c.check();
        await pumpEventQueue();
        expect(c.quarkTooOld, isTrue, reason: address);
        expect(c.offlineReason, Errors.quarkTooOldForApp);

        answering = {address};
        await c.check();
        expect(c.quarkTooOld, isFalse);
        expect(c.offlineReason, isNull);

        // Switched off after the update.
        answering = {};
        tooOld = {};
        await c.check();
        await pumpEventQueue();
        expect(c.quarkTooOld, isFalse);
      }
    });

    test('a service that answers is not blamed for a silent Quark', () async {
      pairings[_lan] = oldPairing;
      final c = build();
      for (var i = 0; i <= ConnectionConfig.serviceUnreachableChecks; i++) {
        await c.check();
        await pumpEventQueue();
      }
      expect(serviceProbes, isNotEmpty);
      expect(c.connectionServiceUnreachable, isFalse);
    });

    test('at home on an own network no phone is paired', () async {
      answering = {_lan, direct};
      status = ownNetwork;
      pairings[_lan] = oldPairing;
      final c = build();
      await c.check();
      expect(host!.ownTailnet, isTrue);
      expect(host!.remoteAddress, direct);
      expect(pairCalls, 0);
      expect(pairings, isEmpty);
      expect(forgotten, 1);
      expect(c.phoneRemoteAccess, PhoneRemoteAccess.ready);
      expect(c.phoneRemoteAccessDetail, isNull);

      answering = {_lan};
      await c.check();
      expect(c.phoneRemoteAccessDetail, Errors.ownNetworkNeeded());
    });

    test('an own network still connecting drops the old address', () async {
      answering = {_lan};
      status = const RemoteAccessStatus(
        enabled: true,
        mode: RemoteAccessMode.customTailnet,
      );
      final c = build();
      await c.check();
      expect(host!.ownTailnet, isTrue);
      expect(host!.remoteAddress, isNull);
    });

    test('an own network is reached directly, with no node', () async {
      host = onOwnNetwork();
      answering = {direct};
      var proxied = 0;
      final c = build(
        hasOnDeviceNode: false,
        embeddedProxy: (_, {String host = ''}) async {
          proxied++;
          return null;
        },
      );
      await c.check();
      expect(c.mode, ConnectionMode.remote);
      expect(c.baseUrl, direct);
      expect(proxied, 0);
      expect((await c.testConnection()).remote, isTrue);
    });

    test('an own network is never used over plain http', () async {
      const plain = 'http://100.64.0.7:80';
      host = onOwnNetwork(plain);
      answering = {plain};
      final c = build();
      await c.check();
      expect(c.mode, ConnectionMode.offline);
      expect(probed, [_lan]);
      expect(c.offlineReason, Errors.ownNetworkNeeded());
    });

    test('a background run uses an own network without a node', () async {
      host = onOwnNetwork();
      answering = {direct};
      final c = build();
      await c.connectForRun();
      expect(c.baseUrl, direct);
      expect(backgroundStarts, isEmpty);
      await c.endRun();
      expect(backgroundStops, 0);
    });
  });
}
