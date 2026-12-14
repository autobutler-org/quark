/// The plain-text remote access report a user copies for support (#3613),
/// and the redactor every line of it goes through.
///
/// The report says what the diagnostics view says, plus versions, platform
/// and times. It must never carry anything sensitive: no keys, tokens,
/// account names, device IDs, full IP addresses or private remote addresses.
/// The lines a caller passes are already plain words built from flags, and
/// [redactDiagnosticText] runs over them and over the one free-text part,
/// [buildRemoteAccessReport]'s `details`, anyway.
library;

import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Text put in place of something [redactDiagnosticText] removed.
const String redactedMarker = '[removed]';

// cspell:ignore tskey nodekey mkey discokey privkey
final List<RegExp> _sensitivePatterns = [
  // Keys in the forms the remote access service and its nodes print.
  RegExp(
    r'\b(?:tskey|nodekey|mkey|discokey|privkey)[-:][\w-]+',
    caseSensitive: false,
  ),
  // Anything with a scheme: http(s) URLs carry hosts and query tokens.
  RegExp(r'\b[a-z][a-z0-9+.-]*://\S+', caseSensitive: false),
  // Email-shaped account names.
  RegExp(r'[\w.+-]+@[\w-]+(?:\.[\w-]+)+'),
  // IPv4 addresses, with or without a port.
  RegExp(r'\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b'),
  // IPv6 addresses: any run around "::", or all eight groups. A time such as
  // 09:41:00 has neither, so it stays.
  RegExp(r'\[?[0-9a-f:]*::[0-9a-f:]*\]?(?::\d+)?', caseSensitive: false),
  RegExp(r'\b(?:[0-9a-f]{1,4}:){7}[0-9a-f]{1,4}\b', caseSensitive: false),
  // Bearer and session tokens, and key=value secrets.
  RegExp(
    r'\b(?:bearer|token|key|secret|password|authorization)\s*[=:]\s*\S+',
    caseSensitive: false,
  ),
  // Household and node names the Quark enrolls under.
  RegExp(r'\bhousehold-[\w-]+', caseSensitive: false),
  RegExp(r'\bquark-[0-9a-f]{4,}\b', caseSensitive: false),
  // Any long unbroken run of token characters: session tokens, IDs, hashes.
  RegExp(r'[A-Za-z0-9_\-+/=]{20,}'),
];

/// [text] with every key, token, account name, ID and address removed.
///
/// [known] are values the caller knows are sensitive (the account name, the
/// Quark's address, a saved household), removed wherever they appear,
/// before the patterns run.
String redactDiagnosticText(String text, {Iterable<String> known = const []}) {
  var out = text;
  final values = [
    for (final value in known)
      if (value.trim().length >= 3) value.trim(),
  ]..sort((a, b) => b.length.compareTo(a.length));
  for (final value in values) {
    out = out.replaceAll(
      RegExp(RegExp.escape(value), caseSensitive: false),
      redactedMarker,
    );
  }
  for (final pattern in _sensitivePatterns) {
    out = out.replaceAll(pattern, redactedMarker);
  }
  return out;
}

/// Where [address] points, in a few words and without the address itself:
/// "private network", "local name", "internet address", or "not set".
String describeAddress(String? address) {
  if (address == null || address.trim().isEmpty) return 'not set';
  final host = (Uri.tryParse(address)?.host ?? '').toLowerCase();
  if (host.isEmpty) return 'set';
  final ip = _ipv4(host);
  if (ip != null) {
    final [a, b, ...] = ip;
    final private =
        a == 10 ||
        a == 127 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 169 && b == 254) ||
        (a == 100 && b >= 64 && b <= 127);
    return private ? 'private network' : 'internet address';
  }
  if (host.contains(':')) {
    final private =
        host == '::1' ||
        host.startsWith('fc') ||
        host.startsWith('fd') ||
        host.startsWith('fe80');
    return private ? 'private network' : 'internet address';
  }
  if (!host.contains('.') || host.endsWith('.local')) return 'local name';
  return 'internet name';
}

List<int>? _ipv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return null;
  final numbers = parts.map(int.tryParse).toList();
  if (numbers.any((n) => n == null || n < 0 || n > 255)) return null;
  return numbers.cast<int>();
}

/// The report for [subject] ("your Quark" or "this phone"): a header with
/// [appVersion], [quarkVersion], [platform] and [now], each of
/// [diagnostics] as "label: value", and [details] under its own heading.
///
/// Every line goes through [redactDiagnosticText] with [known].
String buildRemoteAccessReport({
  required String subject,
  required List<RemoteAccessDiagnostic> diagnostics,
  required String appVersion,
  required String? quarkVersion,
  required String platform,
  required DateTime now,
  Map<String, String> details = const {},
  Iterable<String> known = const [],
}) {
  String clean(String text) => redactDiagnosticText(text, known: known);
  final lines = <String>[
    'Quark remote access report: $subject',
    'Made: ${now.toUtc().toIso8601String()}',
    'App version: ${clean(appVersion.isEmpty ? 'unknown' : appVersion)}',
    'Quark version: ${clean(quarkVersion == null || quarkVersion.isEmpty ? 'unknown' : quarkVersion)}',
    'Platform: ${clean(platform)}',
    '',
    for (final diagnostic in diagnostics)
      '${clean(diagnostic.label)}: ${clean(diagnostic.value)}',
    if (details.isNotEmpty) ...[
      '',
      'Details:',
      for (final MapEntry(:key, :value) in details.entries)
        '${clean(key)}: ${clean(value)}',
    ],
  ];
  return '${lines.join('\n')}\n';
}

/// The platform this app runs on, for a report: "Android", "iOS", "web" and
/// so on.
String reportPlatform() {
  if (kIsWeb) return 'web';
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => 'Android',
    TargetPlatform.iOS => 'iOS',
    TargetPlatform.macOS => 'macOS',
    TargetPlatform.windows => 'Windows',
    TargetPlatform.linux => 'Linux',
    TargetPlatform.fuchsia => 'Fuchsia',
  };
}
