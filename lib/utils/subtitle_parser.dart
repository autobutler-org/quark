// cspell:ignore WEBVTT lrm rlm centiseconds marginl marginr marginv

import 'dart:convert';
import 'dart:typed_data';

import 'package:quark_widgets/quark_widgets.dart' show SubtitleCue;

/// Reads a subtitle file's text from its bytes. A byte order mark says how:
/// UTF-8, or UTF-16 in either order. Without one the bytes are UTF-8 when
/// they are valid UTF-8, and otherwise Latin-1, which is what an older
/// Western European .srt usually is and which never fails.
String decodeSubtitleBytes(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  if (bytes.length >= 2 &&
      ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
          (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
    final littleEndian = bytes[0] == 0xFF;
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add(
        littleEndian
            ? bytes[i] | (bytes[i + 1] << 8)
            : (bytes[i] << 8) | bytes[i + 1],
      );
    }
    return String.fromCharCodes(units);
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

/// The cues of a subtitle file in [format] (srt, vtt, ass or ssa), earliest
/// first, as plain text: styling and positioning are dropped. Cues that
/// cannot be read are skipped rather than failing the whole file, and an
/// unknown format has none.
List<SubtitleCue> parseSubtitles(String text, String format) {
  final normalized = text
      .replaceFirst('﻿', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  final cues = switch (format.toLowerCase()) {
    'srt' || 'vtt' => _parseTimedBlocks(normalized),
    'ass' || 'ssa' => _parseAss(normalized),
    _ => <SubtitleCue>[],
  };
  cues.sort((a, b) => a.start.compareTo(b.start));
  return cues;
}

final _timestamp = RegExp(r'^(?:(\d+):)?(\d{1,2}):(\d{1,2})(?:[.,](\d+))?$');

/// A timestamp as SRT (`00:01:02,500`), WebVTT (`01:02.500`, hours
/// optional) and ASS (`0:01:02.50`, centiseconds) write it. Null when it is
/// none of those.
Duration? _parseTime(String raw) {
  final match = _timestamp.firstMatch(raw.trim());
  if (match == null) return null;
  final fraction = (match.group(4) ?? '').padRight(3, '0').substring(0, 3);
  return Duration(
    hours: int.parse(match.group(1) ?? '0'),
    minutes: int.parse(match.group(2)!),
    seconds: int.parse(match.group(3)!),
    milliseconds: int.parse(fraction),
  );
}

/// The cue built from a timing and its text once markup is gone; null when
/// the timing does not parse, runs backwards, or nothing is left to show.
SubtitleCue? _cue(String? start, String? end, String text) {
  final from = start == null ? null : _parseTime(start);
  final to = end == null ? null : _parseTime(end);
  if (from == null || to == null || to <= from || text.trim().isEmpty) {
    return null;
  }
  return SubtitleCue(start: from, end: to, text: text.trim());
}

final _tag = RegExp(r'<[^>]*>');
final _assOverride = RegExp(r'\{[^}]*\}');
const _entities = {
  '&amp;': '&',
  '&lt;': '<',
  '&gt;': '>',
  '&quot;': '"',
  '&apos;': "'",
  '&nbsp;': ' ',
  '&lrm;': '‎',
  '&rlm;': '‏',
};

/// Text with its HTML-like tags (`<i>`, `<font …>`, `<v Name>`, `<c.red>`,
/// WebVTT's inline timestamps), its `{\an8}` override blocks and its
/// character references taken out.
String _plain(String text) {
  var plain = text.replaceAll(_tag, '').replaceAll(_assOverride, '');
  _entities.forEach((entity, char) => plain = plain.replaceAll(entity, char));
  return plain;
}

/// SRT and WebVTT: blocks separated by a blank line, each with a timing
/// line, `start --> end` and for WebVTT the cue's settings after it, and its
/// text under that. A block with no timing line (WebVTT's header, NOTE,
/// STYLE and REGION blocks, SRT's stray lines) is skipped.
List<SubtitleCue> _parseTimedBlocks(String text) {
  final cues = <SubtitleCue>[];
  for (final block in text.split(RegExp(r'\n[ \t]*\n'))) {
    final lines = block.split('\n');
    final timing = lines.indexWhere((line) => line.contains('-->'));
    if (timing < 0) continue;
    final parts = lines[timing].split('-->');
    final end = parts[1].trim().split(RegExp(r'\s+')).first;
    final cue = _cue(
      parts[0],
      end,
      lines.skip(timing + 1).map(_plain).join('\n'),
    );
    if (cue != null) cues.add(cue);
  }
  return cues;
}

/// ASS and SSA: the `Dialogue:` lines of the `[Events]` section, whose fields
/// are named by its `Format:` line, Text last and free to hold commas. `\N`
/// and `\n` are line breaks and `\h` a space.
List<SubtitleCue> _parseAss(String text) {
  final cues = <SubtitleCue>[];
  var inEvents = false;
  // The format every ASS file declares; SSA's starts with Marked rather
  // than Layer, which is the same count of fields.
  var fields = const [
    'layer',
    'start',
    'end',
    'style',
    'name',
    'marginl',
    'marginr',
    'marginv',
    'effect',
    'text',
  ];
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      inEvents = line.toLowerCase() == '[events]';
      continue;
    }
    if (!inEvents) continue;
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final kind = line.substring(0, colon).trim().toLowerCase();
    final value = line.substring(colon + 1);
    if (kind == 'format') {
      fields = value.split(',').map((f) => f.trim().toLowerCase()).toList();
      continue;
    }
    if (kind != 'dialogue') continue;
    final values = <String>[];
    var rest = value;
    for (var i = 0; i < fields.length - 1; i++) {
      final comma = rest.indexOf(',');
      if (comma < 0) break;
      values.add(rest.substring(0, comma));
      rest = rest.substring(comma + 1);
    }
    if (values.length != fields.length - 1) continue;
    values.add(rest);
    String? field(String name) {
      final i = fields.indexOf(name);
      return i < 0 ? null : values[i];
    }

    final body = _plain(
      field('text') ?? '',
    ).replaceAll(RegExp(r'\\[Nn]'), '\n').replaceAll(r'\h', ' ');
    final cue = _cue(field('start'), field('end'), body);
    if (cue != null) cues.add(cue);
  }
  return cues;
}
