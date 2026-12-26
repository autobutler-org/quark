// cspell:ignore WEBVTT Bonjour Ça Marked Fontname

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/subtitle_parser.dart';
import 'package:quark_widgets/quark_widgets.dart' show SubtitleCue;

SubtitleCue cue(int startMs, int endMs, String text) => SubtitleCue(
  start: Duration(milliseconds: startMs),
  end: Duration(milliseconds: endMs),
  text: text,
);

void main() {
  test('parseSubtitles parses SRT, WebVTT, ASS, SSA and unknown formats', () {
    final cases = <(String, String, String, List<SubtitleCue>)>[
      (
        'SRT numbered blocks, multi-line text and CRLF',
        'srt',
        '1\r\n00:00:01,000 --> 00:00:02,500\r\nHello\r\n\r\n'
            '2\r\n00:00:03,000 --> 00:00:05,000\r\nTwo\r\nlines\r\n\r\n'
            '3\r\n01:02:03,004 --> 01:02:04,000\r\nLate\r\n',
        [
          cue(1000, 2500, 'Hello'),
          cue(3000, 5000, 'Two\nlines'),
          cue(3723004, 3724000, 'Late'),
        ],
      ),
      (
        'SRT drops styling tags, override blocks and entities',
        'SRT',
        '1\n00:00:01,000 --> 00:00:02,000\n'
            '{\\an8}<i>Quiet</i> <font color="#ff0">please</font> &amp; thanks\n',
        [cue(1000, 2000, 'Quiet please & thanks')],
      ),
      (
        'SRT skips unreadable blocks',
        'srt',
        '1\n00:00:01,000 --> nonsense\nBroken\n\n'
            '2\n00:00:05,000 --> 00:00:04,000\nBackwards\n\n'
            '3\n00:00:06,000 --> 00:00:07,000\n\n\n'
            'stray line\n\n'
            '4\n00:00:08,000 --> 00:00:09,000\nFine\n',
        [cue(8000, 9000, 'Fine')],
      ),
      (
        'SRT sorts out-of-order cues',
        'srt',
        '2\n00:00:05,000 --> 00:00:06,000\nSecond\n\n'
            '1\n00:00:01,000 --> 00:00:02,000\nFirst\n',
        [cue(1000, 2000, 'First'), cue(5000, 6000, 'Second')],
      ),
      (
        'WebVTT skips header, notes, styles and reads cue settings',
        'vtt',
        'WEBVTT - a title\n\n'
            'NOTE written by hand\n\n'
            'STYLE\n::cue { color: lime }\n\n'
            'intro\n00:01.000 --> 00:02.000 align:start line:0\n'
            '<v Ann>Bonjour</v>\n\n'
            '00:00:03.500 --> 00:00:04.000\n'
            '<c.yellow>Ça</c> <00:00:03.700>va &lt;3\n',
        [cue(1000, 2000, 'Bonjour'), cue(3500, 4000, 'Ça va <3')],
      ),
      (
        'ASS reads Dialogue lines by Format line with commas',
        'ass',
        '[Script Info]\nTitle: Test\n\n'
            '[V4+ Styles]\nFormat: Name, Fontname\nStyle: Default,Arial\n\n'
            '[Events]\n'
            'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
            'Comment: 0,0:00:00.00,0:00:09.00,Default,,0,0,0,,Not shown\n'
            r'Dialogue: 0,0:00:01.50,0:00:03.00,Default,,0,0,0,,{\b1}Well,{\b0} hello\Nthere'
            '\n'
            r'Dialogue: 0,0:01:00.05,0:01:01.00,Default,,0,0,0,,non\hbreaking'
            '\n',
        [
          cue(1500, 3000, 'Well, hello\nthere'),
          cue(60050, 61000, 'non breaking'),
        ],
      ),
      (
        'SSA follows reordered and short Format lines',
        'ssa',
        '[Events]\n'
            'Format: Marked, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
            'Dialogue: Marked=0,0:00:02.00,0:00:04.00,Default,NTP,0000,0000,0000,,Hi\n'
            '\n[Events]\nFormat: Start, End, Text\n'
            'Dialogue: 0:00:05.00,0:00:06.00,Short format\n',
        [cue(2000, 4000, 'Hi'), cue(5000, 6000, 'Short format')],
      ),
      (
        'ASS ignores Dialogue outside [Events]',
        'ass',
        '[Script Info]\n'
            'Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Nope\n',
        const [],
      ),
      (
        'unknown format has no cues',
        'sub',
        '1\n00:00:01,000 --> 00:00:02,000\nHi\n',
        const [],
      ),
    ];

    for (final (label, format, text, expected) in cases) {
      expect(parseSubtitles(text, format), expected, reason: label);
    }
  });

  test('decodeSubtitleBytes handles UTF-8, BOM, Latin-1 and UTF-16', () {
    final utf8Bytes = utf8.encode('Ça va');
    final utf16Units = 'Hé'.codeUnits;
    final cases = <(String, List<int>, String)>[
      ('UTF-8', utf8Bytes, 'Ça va'),
      ('UTF-8 BOM', [0xEF, 0xBB, 0xBF, ...utf8Bytes], 'Ça va'),
      ('Latin-1 fallback', latin1.encode('Ça va'), 'Ça va'),
      (
        'UTF-16 LE',
        [
          0xFF,
          0xFE,
          for (final u in utf16Units) ...[u & 0xFF, u >> 8],
        ],
        'Hé',
      ),
      (
        'UTF-16 BE',
        [
          0xFE,
          0xFF,
          for (final u in utf16Units) ...[u >> 8, u & 0xFF],
        ],
        'Hé',
      ),
    ];

    for (final (label, bytes, expected) in cases) {
      expect(
        decodeSubtitleBytes(Uint8List.fromList(bytes)),
        expected,
        reason: label,
      );
    }
  });
}
