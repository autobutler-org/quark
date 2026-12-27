import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/thumbnail_version.dart';

class _Counter extends ChangeNotifier with SafeNotifier {}

void main() {
  // The composer's length limit (#2503) keeps every message it lets through
  // under the Quark's ciphertext cap, whatever the message is made of.
  group('ChatConfig', () {
    test('the longest message fits the ciphertext cap in any script', () {
      const n = ChatConfig.maxMessageLength;
      for (final unit in ['a', 'é', '中', '😀']) {
        final text = unit * (n ~/ unit.length);
        expect(text.length, lessThanOrEqualTo(n));
        expect(
          utf8.encode(text).length + ChatConfig.ciphertextOverheadBytes,
          lessThanOrEqualTo(ChatConfig.maxCiphertextBytes),
          reason: unit,
        );
      }
    });
  });

  group('SafeNotifier', () {
    test('notifies until disposed, then drops the call', () {
      final counter = _Counter();
      var heard = 0;
      counter.addListener(() => heard++);

      counter.notifyListeners();
      expect(heard, 1);
      expect(counter.isDisposed, isFalse);

      counter.dispose();
      expect(counter.isDisposed, isTrue);
      // A ChangeNotifier would throw here.
      counter.notifyListeners();
      expect(heard, 1);
    });
  });

  // #4217: the client writes the version the Quark compares `v` against.
  group('thumbnailVersion', () {
    test('the version is the mtime and rotation joined by a dot', () {
      expect(thumbnailVersion(1700000000, 0), '1700000000.0');
      expect(thumbnailVersion(1700000000, 3), '1700000000.3');
    });

    test('a key photo adds its version, as the Quark does (#4159)', () {
      expect(
        thumbnailVersion(1700000000, 1, keyFrame: '9f2c'),
        '1700000000.1.k9f2c',
      );
      expect(thumbnailVersion(1700000000, 1, keyFrame: ''), '1700000000.1');
    });

    test('an unknown mtime leaves the thumbnail unversioned', () {
      expect(thumbnailVersion(0, 1), isNull);
    });

    test('withThumbnailVersion sets v and keeps the rest', () {
      final url = Uri.parse(
        'https://q.local$apiBasePath/thumbnails/a.jpg?serial=s1',
      );
      final versioned = withThumbnailVersion(url, '5.1');
      expect(versioned.queryParameters, {'serial': 's1', 'v': '5.1'});
      expect(withThumbnailVersion(url, null), same(url));
    });
  });
}
