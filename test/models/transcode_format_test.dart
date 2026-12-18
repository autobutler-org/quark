import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/transcode_format.dart';

void main() {
  test('reads the formats list in order', () {
    final formats = TranscodeFormat.listFromJson({
      'formats': [
        {'format': 'mp4', 'label': 'MP4'},
        {'format': 'webm', 'label': 'WebM'},
      ],
    });

    expect(formats.map((f) => f.format), ['mp4', 'webm']);
    expect(formats.map((f) => f.label), ['MP4', 'WebM']);
  });

  test('skips entries that are not objects or name no format', () {
    final formats = TranscodeFormat.listFromJson({
      'formats': [
        'mov',
        {'label': 'Nameless'},
        {'format': 'mkv', 'label': 'MKV'},
      ],
    });

    expect(formats.map((f) => f.format), ['mkv']);
  });

  test('is empty when the list is missing', () {
    expect(TranscodeFormat.listFromJson({}), isEmpty);
  });

  test('reads per-format drop disclosures and ignores malformed entries', () {
    final formats = TranscodeFormat.listFromJson({
      'formats': [
        {
          'format': 'mkv',
          'label': 'MKV',
          'dropWarning': "This version won't keep the subtitles and chapters.",
          'keptSummary': 'It keeps the picture and sound as they are.',
          'keeps': ['video', 'audio'],
          'drops': [
            {
              'kind': 'subtitles',
              'count': 2,
              'labels': ['English', 'Spanish', ''],
              'summary': '2 subtitle tracks',
            },
            {'kind': 'chapters', 'count': 5, 'summary': '5 chapters'},
            {'kind': '', 'summary': 'ignored'},
            'not-an-object',
          ],
        },
        {'format': 'mp4', 'label': 'MP4'},
      ],
    });

    expect(formats, hasLength(2));
    final mkv = formats.first;
    expect(
      mkv.dropWarning,
      "This version won't keep the subtitles and chapters.",
    );
    expect(mkv.keptSummary, 'It keeps the picture and sound as they are.');
    expect(mkv.keeps, ['video', 'audio']);
    expect(mkv.drops, hasLength(2));
    expect(mkv.drops.first.kind, 'subtitles');
    expect(mkv.drops.first.count, 2);
    expect(mkv.drops.first.labels, ['English', 'Spanish']);
    expect(mkv.drops.last.kind, 'chapters');
    expect(mkv.drops.last.count, 5);

    final mp4 = formats.last;
    expect(mp4.drops, isEmpty);
    expect(mp4.keeps, isEmpty);
    expect(mp4.dropWarning, isNull);
    expect(mp4.keptSummary, isNull);
  });
}
