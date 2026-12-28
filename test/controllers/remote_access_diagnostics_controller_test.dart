import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/remote_access_diagnostics_controller.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/error_text.dart';

/// #3613: the Quark's remote access details on Settings › Network.
void main() {
  final at = DateTime.utc(2026, 12, 14, 9, 41);

  RemoteAccessDiagnostics diagnostics({bool? answering}) =>
      RemoteAccessDiagnostics(
        requested: true,
        enabled: true,
        needsSetup: false,
        setUp: true,
        canPairDevices: true,
        connected: answering ?? true,
        state: QuarkNodeState.connected,
        addressAssigned: true,
        checkedAt: at,
        testAnswering: answering,
        testedAt: answering == null ? null : at,
      );

  test('loads the lines and the Quark version once', () async {
    final asked = <bool>[];
    var versionReads = 0;
    final c = RemoteAccessDiagnosticsController(
      getDiagnostics: ({bool test = false}) async {
        asked.add(test);
        return diagnostics(answering: test ? true : null);
      },
      quarkVersion: () async {
        versionReads++;
        return '1.4.0 (abc1234)';
      },
      now: () => at,
    );
    addTearDown(c.dispose);
    expect(c.lines, isEmpty);
    expect(c.report(appVersion: '1', platform: 'iOS'), isNull);

    await c.load();
    expect(c.lines.map((l) => l.id), contains('connected'));
    expect(c.lines.map((l) => l.id), isNot(contains('test')));

    await c.test();
    expect(asked, [false, true]);
    expect(versionReads, 1);
    expect(c.isTesting, isFalse);
    expect(c.lines.map((l) => l.id), contains('test'));
    final report = c.report(appVersion: '1.4.0 (52)', platform: 'iOS')!;
    expect(report, contains('Quark version: 1.4.0 (abc1234)'));
    expect(report, contains('Connection test: Your Quark answered'));
  });

  test('a failed read says so through Errors', () async {
    const failure = ApiException(403, 'admin only');
    final c = RemoteAccessDiagnosticsController(
      getDiagnostics: ({bool test = false}) async => throw failure,
      quarkVersion: () async => null,
    );
    addTearDown(c.dispose);
    await c.load();
    expect(c.error, Errors.message(failure, 'load remote access details'));
    expect(c.isLoading, isFalse);
  });

  test('the problem code becomes plain words, never the raw error', () {
    final d = RemoteAccessDiagnostics.fromJson({
      'requested': true,
      'enabled': true,
      'setUp': true,
      'canPairDevices': true,
      'connected': false,
      'state': 'failed',
      'problem': 'keyRejected',
      'addressAssigned': false,
      'lastFailure': '2026-12-14T09:41:00Z',
      'test': {'answering': false, 'at': '2026-12-14T09:42:00Z'},
      'checkedAt': '2026-12-14T09:42:00Z',
    });
    expect(d.state, QuarkNodeState.failed);
    expect(d.lastFailure, DateTime.utc(2026, 12, 14, 9, 41));
    expect(d.testAnswering, isFalse);
    expect(d.lastContact, isNull);
    expect(QuarkNodeState.parse('something new'), QuarkNodeState.stopped);
    expect(
      Errors.quarkRemoteAccessProblem(d.problem),
      contains('Turn remote access off and on again'),
    );
    expect(
      Errors.quarkRemoteAccessProblem('serviceUnreachable'),
      contains("couldn't reach its remote access service"),
    );
  });
}
