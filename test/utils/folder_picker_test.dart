import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/folder_picker.dart';
import 'package:quark/utils/folder_picker_io.dart';
import 'package:quark/utils/upload_tree_utils.dart';

/// Compiling this file is half the point: it resolves the conditional import
/// to the dart:io side of the folder picker, so a break there fails the suite
/// instead of waiting for a desktop build.
void main() {
  test('desktop can pick a folder, mobile cannot', () {
    // Mobile is deliberately out of scope — Android returns protected paths
    // and iOS has no directory chooser at all, so the action is hidden there
    // rather than offered broken.
    final expected = Platform.isLinux || Platform.isMacOS || Platform.isWindows;
    expect(isFolderPickerSupported, expected);
  });

  test('a separate Photos picker is only needed on iOS', () {
    expect(isPhotoLibraryPickerNeeded, Platform.isIOS);
  });

  test('the Photos accept filter is images and videos, not capture', () {
    expect(kPhotoUploadAccept, 'image/*,video/*');
  });

  test('iPhone and iPad user agents need the Photos picker', () {
    expect(
      isIosPhotoLibraryClient(
        userAgent:
            'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
            'AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1',
        platform: 'iPhone',
        maxTouchPoints: 5,
      ),
      isTrue,
    );
    expect(
      isIosPhotoLibraryClient(
        userAgent:
            'Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) '
            'AppleWebKit/605.1.15 Version/17.0 Mobile/15E148 Safari/604.1',
        platform: 'iPad',
        maxTouchPoints: 5,
      ),
      isTrue,
    );
  });

  test('iPadOS desktop-mode Safari still needs the Photos picker', () {
    // iPadOS 13+ defaults to a Macintosh UA. Touch points are the tell.
    expect(
      isIosPhotoLibraryClient(
        userAgent:
            'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
            'AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15',
        platform: 'MacIntel',
        maxTouchPoints: 5,
      ),
      isTrue,
    );
  });

  test('a real Mac does not need a separate Photos picker', () {
    expect(
      isIosPhotoLibraryClient(
        userAgent:
            'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
            'AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15',
        platform: 'MacIntel',
        maxTouchPoints: 0,
      ),
      isFalse,
    );
  });

  test('Android Chrome does not need a separate Photos picker', () {
    expect(
      isIosPhotoLibraryClient(
        userAgent:
            'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
            'Chrome/128.0.0.0 Mobile Safari/537.36',
        platform: 'Linux armv8l',
        maxTouchPoints: 5,
      ),
      isFalse,
    );
  });

  group('walkUploadDirectory (#6092)', () {
    late Directory tempRoot;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('quark_folder_pick_');
    });

    tearDown(() {
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    });

    test(
      'walks a folder of more than 2,000 files without truncating',
      () async {
        for (var d = 0; d < 5; d++) {
          final sub = Directory('${tempRoot.path}/album_$d')..createSync();
          for (var i = 0; i < 425; i++) {
            File('${sub.path}/photo_$i.jpg').writeAsStringSync('x');
          }
        }

        final result = await walkUploadDirectory(tempRoot);

        expect(result.uploads, hasLength(2125));
        expect(result.truncated, isFalse);
        expect(result.skippedOverLimit, 0);
        expect(result.skippedTooDeep, 0);
        expect(result.skippedUnreadable, 0);
        expect(result.needsConfirmation(), isTrue);
        expect(result.uploads.map((u) => u.relativeDir).toSet(), {
          'album_0',
          'album_1',
          'album_2',
          'album_3',
          'album_4',
        });
      },
    );

    test('enforces depth cap, file ceiling, and skips symlinks', () async {
      final outside = Directory.systemTemp.createTempSync('quark_outside_');
      addTearDown(() => outside.deleteSync(recursive: true));
      File('${outside.path}/secret.txt').writeAsStringSync('secret');

      File('${tempRoot.path}/root_a.txt').writeAsStringSync('a');
      File('${tempRoot.path}/root_b.txt').writeAsStringSync('b');
      final sub1 = Directory('${tempRoot.path}/d1')..createSync();
      File('${sub1.path}/inside.txt').writeAsStringSync('c');
      final sub2 = Directory('${sub1.path}/d2')..createSync();
      File('${sub2.path}/ok.txt').writeAsStringSync('d');
      final tooDeep = Directory('${sub2.path}/d3')..createSync();
      File('${tooDeep.path}/too_deep.txt').writeAsStringSync('e');

      if (!Platform.isWindows) {
        Link('${tempRoot.path}/escaped').createSync(outside.path);
      }

      final result = await walkUploadDirectory(
        tempRoot,
        maxDepth: 2,
        maxFiles: 3,
      );

      expect(result.uploads, hasLength(3));
      expect(result.truncated, isTrue);
      expect(result.skippedOverLimit, 1);
      expect(result.skippedTooDeep, 1);
      expect(
        result.uploads.any((u) => u.name == 'secret.txt'),
        isFalse,
        reason: 'symlinks out of the folder must never be followed',
      );
    });

    test('counts an unreadable subfolder instead of aborting the walk', () async {
      if (Platform.isWindows) {
        return;
      }
      // Running as root ignores chmod 000, so guard against root in containers.
      final uidResult = Process.runSync('id', ['-u']);
      if ('${uidResult.stdout}'.trim() == '0') {
        return;
      }

      File('${tempRoot.path}/keep.txt').writeAsStringSync('ok');
      final locked = Directory('${tempRoot.path}/locked')..createSync();
      File('${locked.path}/hidden.txt').writeAsStringSync('no');
      Process.runSync('chmod', ['000', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['700', locked.path]));

      final result = await walkUploadDirectory(tempRoot);

      expect(result.uploads.map((u) => u.name), ['keep.txt']);
      expect(result.skippedUnreadable, 1);
      expect(uploadSkipNote(result), 'Skipped 1 unreadable item');
    });
  });
}
