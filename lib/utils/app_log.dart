// cspell:ignore mobi gcode

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/utils/app_log_config.dart';
import 'package:quark/utils/app_log_sink.dart';

/// The app's own log, kept on the client's disk so it survives a crash and
/// does not depend on the Quark being reachable (#1822).
///
/// [guard] records every uncaught error; [info] and [error] are for the app
/// to call. Nothing here throws. Never pass a secret: a session token, a
/// password, a vault entry or a chat key does not belong in a log.
/// [redactLogText] runs over every entry as a backstop, not as permission.
class AppLog {
  /// [sink] is where entries go, [now] stamps them, and [maxShareBytes] caps
  /// what [readForSharing] returns; tests pass fakes and smaller caps.
  AppLog({
    AppLogSink? sink,
    DateTime Function()? now,
    this.maxShareBytes = AppLogConfig.maxShareBytes,
  }) : _sink = sink ?? appLogSinkPlatform,
       _now = now ?? DateTime.now;

  /// The log every part of the app writes to.
  static final AppLog instance = AppLog();

  /// Maximum UTF-8 byte size returned by [readForSharing].
  final int maxShareBytes;

  final AppLogSink _sink;
  final DateTime Function() _now;

  /// Whether this platform keeps the log. False on the web.
  bool get persists => _sink.persists;

  /// Records something that happened, for the timeline around an error.
  void info(String message) => _write('INFO', message);

  /// Records a failure, with the thrown [error] and its [stack] when known.
  void error(String message, [Object? error, StackTrace? stack]) =>
      _write('ERROR', message, error, stack);

  /// Everything kept, oldest first.
  Future<String> read() => _sink.read();

  /// What [read] returns, scrubbed again by [redactLogText] and capped to
  /// [maxShareBytes]: the text a user is shown before it leaves the app, and
  /// the only text that does. Entries written by an older build, before a rule
  /// existed, are caught here too.
  Future<String> readForSharing() async =>
      _capShareBytes(redactLogText(await read()), maxShareBytes);

  /// Runs [body] with every uncaught error recorded: what Flutter reports
  /// through [FlutterError.onError], and what escapes an async gap, which
  /// is routed there too. Each error still reaches the handler that was
  /// installed before, so the console shows what it always did.
  ///
  /// Call it once, around everything `main` does: the binding has to be
  /// initialized inside [body] for its callbacks to run in the guarded zone.
  void guard(Future<void> Function() body) {
    final present = FlutterError.onError;
    FlutterError.onError = (details) {
      error(
        'Uncaught error in ${details.library ?? 'the app'}',
        details.exception,
        details.stack,
      );
      present?.call(details);
    };
    runZonedGuarded(
      body,
      (e, stack) => FlutterError.reportError(
        FlutterErrorDetails(exception: e, stack: stack, library: 'quark'),
      ),
    );
  }

  void _write(
    String level,
    String message, [
    Object? error,
    StackTrace? stack,
  ]) {
    try {
      final text = [
        message,
        if (error != null) _describe(error),
        ?stack,
      ].join('\n').trimRight();
      // Cut before redacting, so the patterns only ever run over a bounded
      // entry.
      final capped = text.length > AppLogConfig.maxEntryChars
          ? '${text.substring(0, AppLogConfig.maxEntryChars)}…'
          : text;
      _sink.write(
        '${_now().toUtc().toIso8601String()} $level ${redactLogText(capped)}\n',
      );
    } catch (_) {
      // An error whose toString throws must not take the handler down.
    }
  }
}

/// [error] as the log writes it. A [FormatException] prints the text it
/// failed to parse, which may be a message or a file's contents, so only
/// what went wrong and where is kept.
String _describe(Object error) => switch (error) {
  FormatException(:final message, :final offset) =>
    'FormatException: $message${offset == null ? '' : ' (at offset $offset)'}',
  _ => '$error',
};

/// Keeps at most the last [maxBytes] UTF-8 bytes of [text], starting on a
/// clean line boundary when earlier entries had to be trimmed.
String _capShareBytes(String text, int maxBytes) {
  final bytes = utf8.encode(text);
  if (bytes.length <= maxBytes) return text;
  var start = bytes.length - maxBytes;
  // Never start in the middle of a multi-byte UTF-8 sequence.
  while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
    start++;
  }
  final cutMidLine = start > 0 && bytes[start - 1] != 0x0A;
  if (cutMidLine) {
    final nextNewline = bytes.indexOf(0x0A, start);
    if (nextNewline != -1 && nextNewline + 1 < bytes.length) {
      start = nextNewline + 1;
    }
  }
  return utf8.decode(bytes.sublist(start));
}

final _credentialPattern = RegExp(
  '((?:token|password|passwd|secret|authorization|cookie|'
  '(?:api|auth|private|vault|channel|encryption|master|access|recovery|machine)[_-]?key)'
  r'''[\w-]*["']?\s*[=:]\s*)'''
  r'''(?:"[^"]*"|'[^']*'|(?:(?:Bearer|Basic)\s+)?[^\s"'&,;}]+)''',
  caseSensitive: false,
);
final _bearerPattern = RegExp(r'\b(Bearer)\s+[^\s"]+', caseSensitive: false);
final _doubleQuotedPattern = RegExp(r'"[^"\n]*"');
final _singleQuotedPattern = RegExp(r"(?<!\w)'[^'\n]*'(?!\w)");
final _urlPattern = RegExp(
  r'''\b([a-zA-Z][a-zA-Z0-9+.-]*://)([^\s/?#"'<>()]*@)?'''
  r'''([^\s/?#"'<>()]*)([^\s"'<>()]*)''',
);
final _apiRoutePattern = RegExp(r'^/api/v\d+/[\w-]+');
final _trailingPunctuation = RegExp(r'[.,;:!?]+$');
final _pathPattern = RegExp(
  r'''(?<![\w:/\\.~])(?:~|[A-Za-z]:)?[/\\](?=[^\s/\\])[^\s"'<>()]+''',
);
final _fileNamePattern = RegExp(
  r'(?<![\w/\\.-])[\w-][\w.-]*\.(?:'
  'jpe?g|png|gif|heic|heif|webp|tiff?|bmp|dng|raw|cr2|cr3|nef|arw|orf|rw2|'
  'mp4|mov|m4v|mkv|avi|webm|3gp|mp3|m4a|flac|wav|ogg|opus|aac|'
  'pdf|docx?|xlsx?|pptx?|odt|ods|odp|txt|md|csv|rtf|epub|fb2|fbz|mobi|cbz|'
  'zip|tar|gz|tgz|7z|rar|json|xml|html?|ics|vcf|eml|stl|gcode|'
  r'qdoc|qsheet|qslide)\b',
  caseSensitive: false,
);

/// [text] with what must never leave the device taken out (#1822):
///
/// - a credential: a `token=…`, `password: …` or `Authorization: …` pair,
///   a bare `Bearer …`, and the `user:pass@` of a URL become `[redacted]`;
/// - quoted text, which is how errors carry a message, a file name or a
///   response body, becomes `"[text]"`;
/// - a URL keeps its scheme, its host and the `/api/v0/<area>` it called,
///   and the rest becomes `/[path]`;
/// - a folder path, `/home/ada/…` or `C:\Users\…`, becomes `[path]`;
/// - a file name with a known extension, `IMG_1234.jpg`, becomes `[file]`.
///
/// Running it twice gives the same result as running it once, so text
/// that was already scrubbed when it was written can be scrubbed again
/// before it is shared. It matches shapes, not secrets: it cannot
/// recognize one that arrives with no label, no quotes and no extension.
String redactLogText(String text) => text
    .replaceAllMapped(_credentialPattern, (m) => '${m[1]}[redacted]')
    .replaceAllMapped(_bearerPattern, (m) => '${m[1]} [redacted]')
    .replaceAll(_doubleQuotedPattern, '"[text]"')
    .replaceAll(_singleQuotedPattern, "'[text]'")
    .replaceAllMapped(_urlPattern, (m) {
      // Punctuation that ends the sentence is not part of the URL.
      final tail = _trailingPunctuation.stringMatch(m[4]!) ?? '';
      final path = m[4]!.substring(0, m[4]!.length - tail.length);
      final route = _apiRoutePattern.stringMatch(path) ?? '';
      final rest = path.length > route.length ? '/[path]' : '';
      return '${m[1]}${m[2] == null ? '' : '[redacted]@'}${m[3]}'
          '$route$rest$tail';
    })
    .replaceAll(_pathPattern, '[path]')
    .replaceAll(_fileNamePattern, '[file]');
