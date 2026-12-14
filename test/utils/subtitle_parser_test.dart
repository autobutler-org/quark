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
  group('SRT', () {
    test('reads numbered blocks, multi-line text and CRLF endings', () {
      const srt =
          '1\r\n00:00:01,000 --> 00:00:02,500\r\nHello\r\n\r\n'
          '2\r\n00:00:03,000 --> 00:00:05,000\r\nTwo\r\nlines\r\n\r\n'
          '3\r\n01:02:03,004 --> 01:02:04,000\r\nLate\r\n';
      expect(parseSubtitles(srt, 'srt'), [
        cue(1000, 2500, 'Hello'),
        cue(3000, 5000, 'Two\nlines'),
        cue(3723004, 3724000, 'Late'),
      ]);
    });

    test('drops styling tags, override blocks and entities', () {
      const srt =
          '1\n00:00:01,000 --> 00:00:02,000\n'
          '{\\an8}<i>Quiet</i> <font color="#ff0">please</font> &amp; thanks\n';
      expect(parseSubtitles(srt, 'SRT'), [
        cue(1000, 2000, 'Quiet please & thanks'),
      ]);
    });

    test('skips a block it cannot read and keeps the rest', () {
      const srt =
          '1\n00:00:01,000 --> nonsense\nBroken\n\n'
          '2\n00:00:05,000 --> 00:00:04,000\nBackwards\n\n'
          '3\n00:00:06,000 --> 00:00:07,000\n\n\n'
          'stray line\n\n'
          '4\n00:00:08,000 --> 00:00:09,000\nFine\n';
      expect(parseSubtitles(srt, 'srt'), [cue(8000, 9000, 'Fine')]);
    });

    test('sorts cues that are out of order', () {
      const srt =
          '2\n00:00:05,000 --> 00:00:06,000\nSecond\n\n'
          '1\n00:00:01,000 --> 00:00:02,000\nFirst\n';
      expect(parseSubtitles(srt, 'srt').map((c) => c.text), [
        'First',
        'Second',
      ]);
    });
  });

  group('WebVTT', () {
    test('skips the header, notes and styles, and reads cue settings', () {
      const vtt =
          'WEBVTT - a title\n\n'
          'NOTE written by hand\n\n'
          'STYLE\n::cue { color: lime }\n\n'
          'intro\n00:01.000 --> 00:02.000 align:start line:0\n'
          '<v Ann>Bonjour</v>\n\n'
          '00:00:03.500 --> 00:00:04.000\n'
          '<c.yellow>Ça</c> <00:00:03.700>va &lt;3\n';
      expect(parseSubtitles(vtt, 'vtt'), [
        cue(1000, 2000, 'Bonjour'),
        cue(3500, 4000, 'Ça va <3'),
      ]);
    });
  });

  group('ASS and SSA', () {
    test('reads Dialogue lines by the Format line, commas in the text', () {
      const ass =
          '[Script Info]\nTitle: Test\n\n'
          '[V4+ Styles]\nFormat: Name, Fontname\nStyle: Default,Arial\n\n'
          '[Events]\n'
          'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
          'Comment: 0,0:00:00.00,0:00:09.00,Default,,0,0,0,,Not shown\n'
          r'Dialogue: 0,0:00:01.50,0:00:03.00,Default,,0,0,0,,{\b1}Well,{\b0} hello\Nthere'
          '\n'
          r'Dialogue: 0,0:01:00.05,0:01:01.00,Default,,0,0,0,,non\hbreaking'
          '\n';
      expect(parseSubtitles(ass, 'ass'), [
        cue(1500, 3000, 'Well, hello\nthere'),
        cue(60050, 61000, 'non breaking'),
      ]);
    });

    test('follows a Format line in another order, as SSA writes it', () {
      const ssa =
          '[Events]\n'
          'Format: Marked, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
          'Dialogue: Marked=0,0:00:02.00,0:00:04.00,Default,NTP,0000,0000,0000,,Hi\n'
          '\n[Events]\nFormat: Start, End, Text\n'
          'Dialogue: 0:00:05.00,0:00:06.00,Short format\n';
      expect(parseSubtitles(ssa, 'ssa'), [
        cue(2000, 4000, 'Hi'),
        cue(5000, 6000, 'Short format'),
      ]);
    });

    test('ignores Dialogue lines outside [Events]', () {
      const ass =
          '[Script Info]\n'
          'Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Nope\n';
      expect(parseSubtitles(ass, 'ass'), isEmpty);
    });
  });

  test('an unknown format has no cues', () {
    expect(
      parseSubtitles('1\n00:00:01,000 --> 00:00:02,000\nHi\n', 'sub'),
      isEmpty,
    );
  });

  group('decodeSubtitleBytes', () {
    test('reads UTF-8, with or without a byte order mark', () {
      final bytes = utf8.encode('Ça va');
      expect(decodeSubtitleBytes(Uint8List.fromList(bytes)), 'Ça va');
      expect(
        decodeSubtitleBytes(Uint8List.fromList([0xEF, 0xBB, 0xBF, ...bytes])),
        'Ça va',
      );
    });

    test('falls back to Latin-1 for bytes that are not UTF-8', () {
      expect(
        decodeSubtitleBytes(Uint8List.fromList(latin1.encode('Ça va'))),
        'Ça va',
      );
    });

    test('reads UTF-16 in either byte order', () {
      final units = 'Hé'.codeUnits;
      final le = [
        0xFF,
        0xFE,
        for (final u in units) ...[u & 0xFF, u >> 8],
      ];
      final be = [
        0xFE,
        0xFF,
        for (final u in units) ...[u >> 8, u & 0xFF],
      ];
      expect(decodeSubtitleBytes(Uint8List.fromList(le)), 'Hé');
      expect(decodeSubtitleBytes(Uint8List.fromList(be)), 'Hé');
    });
  });
}
