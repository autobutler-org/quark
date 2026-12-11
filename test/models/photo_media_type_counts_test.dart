import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_media_type_counts.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMediaType;

void main() {
  test(
    'reads the counts the Quark sends and skips a kind it does not know',
    () {
      final counts = PhotoMediaTypeCounts.fromJson({
        'counts': {'videos': 4, 'slow-motion': 1, 'stickers': 9, 'raw': 'x'},
        'pending': 12,
      });

      expect(counts.counts, {
        PhotoMediaType.videos: 4,
        PhotoMediaType.slowMotion: 1,
      });
      expect(counts.pending, 12);
    },
  );

  test('reads a malformed answer as no counts', () {
    final counts = PhotoMediaTypeCounts.fromJson({'counts': 'none'});

    expect(counts.counts, isEmpty);
    expect(counts.pending, 0);
  });
}
