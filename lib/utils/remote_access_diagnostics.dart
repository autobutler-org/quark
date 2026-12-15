/// The lines of the remote access diagnostics views (#3613), in plain words:
/// [quarkDiagnostics] for the Quark on Quark admin › Network, and
/// [phoneDiagnostics] for this phone on Settings › General. Each line is
/// built from flags and times only, so nothing sensitive can reach one.
library;

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/remote_access_report.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef _Tone = RemoteAccessDiagnosticTone;

/// [time] as "2026-12-14 09:41" in local time, or [never].
String diagnosticTime(DateTime? time, {required String never}) {
  if (time == null) return never;
  final t = time.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// The Quark's remote access, line by line.
List<RemoteAccessDiagnostic> quarkDiagnostics(RemoteAccessDiagnostics d) {
  final requested = d.requested;
  final notWorking = requested ? _Tone.problem : _Tone.neutral;
  return [
    RemoteAccessDiagnostic(
      id: 'requested',
      label: 'Turned on by an admin',
      value: requested ? 'Yes' : 'No',
      tone: requested ? _Tone.good : _Tone.neutral,
    ),
    RemoteAccessDiagnostic(
      id: 'connected',
      label: 'Actually connected',
      value: d.connected ? 'Yes' : 'No',
      tone: d.connected ? _Tone.good : notWorking,
    ),
    RemoteAccessDiagnostic(
      id: 'state',
      label: 'Status',
      value: switch (d.state) {
        QuarkNodeState.stopped => 'Stopped',
        QuarkNodeState.starting => 'Starting',
        QuarkNodeState.connecting => 'Connecting',
        QuarkNodeState.connected => 'Connected',
        QuarkNodeState.failed => 'Not working',
      },
      tone: switch (d.state) {
        QuarkNodeState.connected => _Tone.good,
        QuarkNodeState.failed => _Tone.problem,
        QuarkNodeState.stopped => notWorking,
        _ => _Tone.warning,
      },
    ),
    if (d.problem != null)
      RemoteAccessDiagnostic(
        id: 'problem',
        label: 'Last problem',
        value: Errors.quarkRemoteAccessProblem(d.problem),
        tone: d.state == QuarkNodeState.failed ? _Tone.problem : _Tone.warning,
      ),
    RemoteAccessDiagnostic(
      id: 'set_up',
      label: 'Setup',
      value: d.setUp
          ? 'Finished'
          : d.needsSetup
          ? 'Not finished. Open the setup to finish it.'
          : 'Not done yet',
      tone: d.setUp
          ? _Tone.good
          : d.needsSetup
          ? _Tone.warning
          : _Tone.neutral,
    ),
    RemoteAccessDiagnostic(
      id: 'can_pair',
      label: 'Devices can be set up',
      value: d.canPairDevices
          ? 'Yes'
          : d.setUp
          ? 'No. This Quark uses a private network you run yourself.'
          : 'No. Finish setup first.',
      tone: d.canPairDevices ? _Tone.good : notWorking,
    ),
    RemoteAccessDiagnostic(
      id: 'address',
      label: 'Remote address',
      value: d.addressAssigned ? 'Assigned' : 'Not assigned',
      tone: d.addressAssigned ? _Tone.good : notWorking,
    ),
    RemoteAccessDiagnostic(
      id: 'last_contact',
      label: 'Last connected',
      value: diagnosticTime(
        d.lastContact,
        never: 'Not since your Quark started',
      ),
    ),
    RemoteAccessDiagnostic(
      id: 'last_failure',
      label: 'Last failed',
      value: diagnosticTime(
        d.lastFailure,
        never: 'Not since your Quark started',
      ),
    ),
    if (d.testAnswering case final answering?)
      RemoteAccessDiagnostic(
        id: 'test',
        label: 'Connection test',
        value:
            '${answering ? 'Your Quark answered on its remote address' : "Your Quark didn't answer on its remote address"} '
            '(${diagnosticTime(d.testedAt, never: 'just now')})',
        tone: answering ? _Tone.good : _Tone.problem,
      ),
  ];
}

/// This device's remote access, line by line, from what [ConnectionController]
/// knows.
List<RemoteAccessDiagnostic> phoneDiagnostics({
  required bool paired,
  required DevicePauseChoice? pause,
  required DateTime? pauseUntil,
  required bool rePairOnHold,
  required PairingOutcome? lastPairing,
  required DateTime? lastPairingAt,
  required PhoneNodeState? nodeState,
  required DateTime? nodeConnectedAt,
  required DateTime? nodeFailedAt,
  required ConnectionMode? mode,
  required RemoteAccessStatus? quark,
  required DateTime? quarkAt,
  required PhoneConnectionTest? test,
  TargetPlatform? platform,
}) {
  final device = thisDevice(platform);
  return [
    RemoteAccessDiagnostic(
      id: 'paired',
      label: 'Set up on $device',
      value: paired ? 'Yes' : 'No',
      tone: paired ? _Tone.good : _Tone.warning,
    ),
    RemoteAccessDiagnostic(
      id: 'paused',
      label: 'Paused',
      value: switch (pause) {
        null => 'No',
        DevicePauseChoice.hour =>
          'For an hour, until ${diagnosticTime(pauseUntil, never: 'soon')}',
        DevicePauseChoice.untilHome => "Until you're home",
        DevicePauseChoice.untilManual => 'Until you turn it back on',
      },
      tone: pause == null ? _Tone.good : _Tone.warning,
    ),
    RemoteAccessDiagnostic(
      id: 're_pair',
      label: 'Waiting to set up again',
      value: rePairOnHold
          ? 'Yes. Your Quark stopped accepting $device, so it sets up again '
                "the next time you're on your home Wi-Fi."
          : 'No',
      tone: rePairOnHold ? _Tone.warning : _Tone.neutral,
    ),
    RemoteAccessDiagnostic(
      id: 'last_pairing',
      label: 'Last setup attempt',
      value: lastPairing == null
          ? 'None since the app started'
          : '${_pairingWords(lastPairing, platform)} (${diagnosticTime(lastPairingAt, never: 'just now')})',
      tone: switch (lastPairing) {
        null => _Tone.neutral,
        PairingOutcome.paired => _Tone.good,
        PairingOutcome.quarkStillConnecting ||
        PairingOutcome.quarkNotConnected => _Tone.warning,
        _ => _Tone.problem,
      },
    ),
    RemoteAccessDiagnostic(
      id: 'node',
      label: 'Remote access on $device',
      value: switch (nodeState) {
        null => 'Not checked yet',
        PhoneNodeState.stopped => 'Stopped',
        PhoneNodeState.starting => 'Starting',
        PhoneNodeState.connected => 'Connected',
        PhoneNodeState.needsSignIn => 'Needs setting up again',
        PhoneNodeState.none => "This device doesn't have it",
      },
      tone: switch (nodeState) {
        PhoneNodeState.connected => _Tone.good,
        PhoneNodeState.needsSignIn => _Tone.problem,
        PhoneNodeState.starting => _Tone.warning,
        _ => _Tone.neutral,
      },
    ),
    RemoteAccessDiagnostic(
      id: 'node_connected',
      label: 'Last connected away from home',
      value: diagnosticTime(
        nodeConnectedAt,
        never: 'Not since the app started',
      ),
    ),
    RemoteAccessDiagnostic(
      id: 'node_failed',
      label: 'Last failed',
      value: diagnosticTime(nodeFailedAt, never: 'Not since the app started'),
    ),
    RemoteAccessDiagnostic(
      id: 'route',
      label: 'Using right now',
      value: switch (mode) {
        ConnectionMode.local => 'Your home network',
        ConnectionMode.remote => 'Remote access',
        ConnectionMode.offline => 'Nothing. Your Quark is out of reach.',
        null => 'Not checked yet',
      },
      tone: switch (mode) {
        ConnectionMode.local || ConnectionMode.remote => _Tone.good,
        ConnectionMode.offline => _Tone.problem,
        null => _Tone.neutral,
      },
    ),
    RemoteAccessDiagnostic(
      id: 'quark',
      label: 'Your Quark says',
      value: quark == null
          ? 'Not heard yet. It tells $device when you are home.'
          : '${!quark.enabled
                    ? 'Remote access is off'
                    : quark.connected
                    ? 'Remote access is on and connected'
                    : 'Remote access is on but not connected'} '
                '(${diagnosticTime(quarkAt, never: 'just now')})',
      tone: quark == null
          ? _Tone.neutral
          : quark.enabled && quark.connected
          ? _Tone.good
          : _Tone.warning,
    ),
    if (test != null) ...[
      RemoteAccessDiagnostic(
        id: 'test_home',
        label: 'Home check',
        value: test.home
            ? 'Your Quark answered on your home network'
            : 'No answer on your home network',
        tone: test.home ? _Tone.good : _Tone.neutral,
      ),
      RemoteAccessDiagnostic(
        id: 'test_remote',
        label: 'Remote check',
        value: switch (test.remote) {
          true => 'Your Quark answered through remote access',
          false => 'No answer through remote access',
          null => "Not tried. Remote access isn't ready on $device.",
        },
        tone: switch (test.remote) {
          true => _Tone.good,
          false => _Tone.problem,
          null => _Tone.neutral,
        },
      ),
    ],
  ];
}

/// [phoneDiagnostics] for what [connection] knows now.
List<RemoteAccessDiagnostic> phoneDiagnosticsOf(
  ConnectionController connection, {
  TargetPlatform? platform,
}) => phoneDiagnostics(
  paired: connection.phoneRemoteAccess == PhoneRemoteAccess.ready,
  pause: connection.pauseChoice,
  pauseUntil: connection.pauseUntil,
  rePairOnHold: connection.rePairOnHold,
  lastPairing: connection.lastPairing,
  lastPairingAt: connection.lastPairingAt,
  nodeState: connection.nodeState,
  nodeConnectedAt: connection.nodeConnectedAt,
  nodeFailedAt: connection.nodeFailedAt,
  mode: connection.mode,
  quark: connection.quarkStatus,
  quarkAt: connection.quarkStatusAt,
  test: connection.lastTest,
  platform: platform,
);

/// This device's report for support: [lines], a coarse note on where [host]'s
/// addresses point, and [setupLog], with [host]'s addresses, support ID and
/// [username] removed wherever they appear.
String phoneRemoteAccessReport({
  required List<RemoteAccessDiagnostic> lines,
  required List<String> setupLog,
  required HostEntry? host,
  required String? username,
  required String appVersion,
  required String? quarkVersion,
  required String platform,
  required DateTime now,
  TargetPlatform? targetPlatform,
}) => buildRemoteAccessReport(
  subject: thisDevice(targetPlatform),
  diagnostics: [
    ...lines,
    RemoteAccessDiagnostic(
      id: 'home_address',
      label: 'Home address',
      value: describeAddress(host?.hostAddress),
    ),
    RemoteAccessDiagnostic(
      id: 'remote_address',
      label: 'Remote address',
      value: host?.remoteAddress == null ? 'not assigned' : 'assigned',
    ),
  ],
  appVersion: appVersion,
  quarkVersion: quarkVersion,
  platform: platform,
  now: now,
  details: {
    'Recent setup steps': setupLog.isEmpty ? 'none' : setupLog.join(' | '),
  },
  known: [
    ?host?.hostAddress,
    ?host?.remoteAddress,
    ?host?.household,
    ?host?.nodeName,
    ?username,
  ],
);

String _pairingWords(PairingOutcome outcome, TargetPlatform? platform) =>
    switch (outcome) {
      PairingOutcome.paired => 'Set up',
      PairingOutcome.quarkRefused => Errors.quarkRefusedThisDevice(platform),
      PairingOutcome.quarkStillConnecting =>
        Errors.quarkRemoteAccessNotConnected,
      PairingOutcome.quarkNotConnected => Errors.devicePairingWaitedForQuark(
        platform,
      ),
      PairingOutcome.nodeDidNotStart => Errors.deviceRemoteAccessDidNotStart(
        platform,
      ),
      PairingOutcome.failed => Errors.devicePairingFailed(platform),
    };
