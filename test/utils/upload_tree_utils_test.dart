import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/upload_tree_utils.dart';

/// Regression coverage for #1614, #1615 and #6092.
///
/// The invariant both hang on: a file picked or dropped inside a folder lands
/// at the same relative path on the server, and the directory it travels in is
/// the sanitized rootDir — never the multipart filename, which the backend
/// strips on purpose (the #1603 collision).
void main() {
  // Built with paths rather than names on purpose: XFile's dart:io
  // implementation ignores the `name` argument and derives the name from the
  // path, while the web implementation — the one that actually runs this code
  // — honours it. Passing a path is the form that means the same thing on
  // both, so these fixtures describe the web's items without lying about them.
  DropItemFile file(String name) => DropItemFile.fromData(_bytes, path: name);

  DropItemDirectory dir(String name, List<DropItem> children) =>
      DropItemDirectory('/$name', children, name: name);

  DropFlattenResult flatten(
    List<DropItem> items, {
    int maxDepth = kMaxUploadDepth,
    int maxFiles = kMaxUploadFiles,
  }) {
    return flattenDroppedItems(
      items,
      maxDepth: maxDepth,
      maxFiles: maxFiles,
      buildUpload: (f, name) async =>
          http.MultipartFile.fromBytes('files', _bytes, filename: name),
    );
  }

  group('sanitizeRelativeDir', () {
    test('keeps an ordinary nested path', () {
      expect(sanitizeRelativeDir('photos/2024'), 'photos/2024');
    });

    test('collapses empty, dot and whitespace segments', () {
      expect(sanitizeRelativeDir('/photos//2024/'), 'photos/2024');
      expect(sanitizeRelativeDir('photos/./2024'), 'photos/2024');
      expect(sanitizeRelativeDir('  photos / 2024 '), 'photos/2024');
      expect(sanitizeRelativeDir('photos/   /2024'), 'photos/2024');
    });

    test('normalizes Windows separators', () {
      expect(sanitizeRelativeDir(r'photos\2024'), 'photos/2024');
    });

    test('returns the root for an empty path', () {
      expect(sanitizeRelativeDir(''), '');
      expect(sanitizeRelativeDir('/'), '');
    });

    test('refuses traversal rather than cleaning it up', () {
      // Rejected, not sanitized to 'etc': a caller must drop the file, because
      // "the user meant photos/etc" is a guess and this is the value that
      // becomes rootDir on the server.
      expect(sanitizeRelativeDir('../etc'), isNull);
      expect(sanitizeRelativeDir('photos/../../etc'), isNull);
      expect(sanitizeRelativeDir('..'), isNull);
      expect(sanitizeRelativeDir(r'..\etc'), isNull);
    });
  });

  group('relativeDirOf', () {
    test('returns the directory part', () {
      expect(relativeDirOf('photos/2024/a.jpg'), 'photos/2024');
    });

    test('returns the root for a bare file name', () {
      expect(relativeDirOf('a.jpg'), '');
    });
  });

  group('uploadTargetPath', () {
    test('joins the relative directory onto the upload path', () {
      expect(uploadTargetPath('/docs', 'photos/2024'), '/docs/photos/2024');
    });

    test('leaves the upload path alone at the root', () {
      expect(uploadTargetPath('/docs', ''), '/docs');
      expect(uploadTargetPath('', ''), '');
    });
  });

  group('flattenDroppedItems', () {
    test('walks into a dropped folder instead of skipping it', () {
      // The #1614 repro: DropItemDirectory is a sibling of DropItemFile, not a
      // subtype, so an `is! DropItemFile` filter discarded the whole folder
      // and reported "No files to upload" while holding the files.
      final result = flatten([
        dir('photos', [
          dir('2024', [file('a.jpg'), file('b.jpg')]),
          file('cover.png'),
        ]),
      ]);

      expect(
        result.uploads.map((u) => '${u.relativeDir}|${u.name}'),
        containsAll([
          'photos/2024|a.jpg',
          'photos/2024|b.jpg',
          'photos|cover.png',
        ]),
      );
      expect(result.truncated, isFalse);
      expect(result.skippedTooDeep, 0);
    });

    test('a drop that lists the same file twice uploads it once', () {
      // The #4381 repro: a drag from the browser's downloads menu reached the
      // app with the one file listed twice, so it uploaded twice and a name
      // clash raised two conflict dialogs.
      final result = flatten([
        file('report.pdf'),
        file('report.pdf'),
        dir('photos', [file('a.jpg'), file('a.jpg')]),
      ]);

      expect(result.uploads.map((u) => '${u.relativeDir}|${u.name}'), [
        '|report.pdf',
        'photos|a.jpg',
      ]);
      expect(result.hasSkipped, isFalse);
    });

    test('still handles loose files at the drop root', () {
      final result = flatten([file('notes.txt')]);

      expect(result.uploads, hasLength(1));
      expect(result.uploads.single.relativeDir, '');
      expect(result.uploads.single.name, 'notes.txt');
    });

    test('a drop with no chunk opener still produces uploads', () {
      // The optional half of #1629: a caller that only knows how to build a
      // whole multipart file keeps working, and its files take the
      // single-request path however large they are.
      final result = flatten([file('notes.txt')]);

      expect(result.uploads.single.openChunkSource, isNull);
    });

    test('threads a chunk opener through to each file', () {
      final opened = <String>[];
      final result = flattenDroppedItems(
        [
          dir('photos', [file('a.jpg')]),
          file('b.jpg'),
        ],
        buildUpload: (f, name) async =>
            http.MultipartFile.fromBytes('files', _bytes, filename: name),
        openChunkSource: (f) async {
          opened.add(f.name);
          return null;
        },
      );

      expect(result.uploads, hasLength(2));
      for (final upload in result.uploads) {
        expect(upload.openChunkSource, isNotNull);
      }

      // Deferred, like build: nothing is opened by walking the tree.
      expect(opened, isEmpty);
    });

    test('files land where the folder said they were', () {
      final result = flatten([
        dir('photos', [
          dir('2024', [file('a.jpg')]),
        ]),
      ]);

      final upload = result.uploads.single;
      expect(
        uploadTargetPath('/vacation', upload.relativeDir),
        '/vacation/photos/2024',
      );
    });

    test('stops at the depth cap rather than recursing forever', () {
      var deepest = dir('leaf', [file('deep.txt')]);
      for (var i = 0; i < 6; i++) {
        deepest = dir('level$i', [deepest]);
      }

      final result = flatten([deepest], maxDepth: 3);

      expect(result.uploads, isEmpty);
      expect(result.skippedTooDeep, 1);
    });

    test('stops at the file cap, counts every skipped file, and says so', () {
      final result = flatten([
        dir('bulk', List.generate(10, (i) => file('f$i.txt'))),
      ], maxFiles: 4);

      expect(result.uploads, hasLength(4));
      expect(result.truncated, isTrue);
      expect(result.skippedOverLimit, 6);
      expect(uploadSkipNote(result), 'Skipped 6 files over the 4-file limit');
    });

    test('keeps a tree of more than 2,000 files intact and flags confirm', () {
      var built = 0;
      final result = flattenDroppedItems(
        [
          dir('archive', [
            dir('2024', List.generate(1200, (i) => file('p$i.jpg'))),
            dir('2025', List.generate(1300, (i) => file('p$i.jpg'))),
          ]),
        ],
        buildUpload: (f, name) async {
          built++;
          return http.MultipartFile.fromBytes('files', _bytes, filename: name);
        },
      );

      expect(result.uploads, hasLength(2500));
      expect(result.truncated, isFalse);
      expect(result.skippedOverLimit, 0);
      expect(result.needsConfirmation(), isTrue);
      expect(built, 0, reason: 'walking must not read file bytes up front');
    });

    test('confirmation threshold triggers only past 2,000 files or on cap', () {
      final atThreshold = flatten([
        dir(
          'exact',
          List.generate(kLargeUploadConfirmThreshold, (i) => file('f$i.txt')),
        ),
      ]);
      expect(atThreshold.uploads, hasLength(2000));
      expect(atThreshold.needsConfirmation(), isFalse);

      final overThreshold = flatten([
        dir(
          'over',
          List.generate(
            kLargeUploadConfirmThreshold + 1,
            (i) => file('f$i.txt'),
          ),
        ),
      ]);
      expect(overThreshold.uploads, hasLength(2001));
      expect(overThreshold.needsConfirmation(), isTrue);
    });

    test('drops a folder whose name would escape the upload root', () {
      final result = flatten([
        dir('..', [file('escape.txt')]),
      ]);

      expect(result.uploads, isEmpty);
      expect(result.skippedUnreadable, 1);
    });

    test('skips an unnamed file rather than uploading a blank name', () {
      final result = flatten([file('   ')]);

      expect(result.uploads, isEmpty);
      expect(result.skippedUnreadable, 1);
    });

    test('builds each multipart file only when asked', () async {
      var built = 0;
      final result = flattenDroppedItems(
        [
          dir('photos', [file('a.jpg'), file('b.jpg')]),
        ],
        buildUpload: (f, name) async {
          built++;
          return http.MultipartFile.fromBytes('files', _bytes, filename: name);
        },
      );

      // Nothing is read up front — a folder upload cannot hold every file's
      // bytes at once.
      expect(built, 0);

      await result.uploads.first.build();
      expect(built, 1);
    });
  });

  group('collectPickedFolderUploads', () {
    test('collects a web folder pick of more than 2,000 files lazily', () {
      var built = 0;
      final items = List.generate(
        2450,
        (i) => (
          name: 'img_$i.jpg',
          relativePath: 'backup/year_${i ~/ 500}/img_$i.jpg',
        ),
      );

      final result =
          collectPickedFolderUploads<({String name, String relativePath})>(
            itemCount: items.length,
            itemAt: (i) => items[i],
            nameOf: (item) => item.name,
            relativePathOf: (item) => item.relativePath,
            toPendingUpload: (item, relativeDir, name) => PendingUpload(
              relativeDir: relativeDir,
              name: name,
              build: () async {
                built++;
                return http.MultipartFile.fromBytes(
                  'files',
                  _bytes,
                  filename: name,
                );
              },
            ),
          );

      expect(result.uploads, hasLength(2450));
      expect(result.uploads.first.relativeDir, 'backup/year_0');
      expect(result.uploads.last.relativeDir, 'backup/year_4');
      expect(result.truncated, isFalse);
      expect(result.hasSkipped, isFalse);
      expect(result.needsConfirmation(), isTrue);
      expect(built, 0);
    });

    test('counts depth-capped, ceiling-capped, and unreadable items', () {
      final items = <({String name, String relativePath})?>[
        null,
        (name: '   ', relativePath: 'trip/   '),
        (name: 'escape.txt', relativePath: 'trip/../../escape.txt'),
        (name: 'deep1.txt', relativePath: 'a/b/c/d/deep1.txt'),
        (name: 'deep2.txt', relativePath: 'a/b/c/d/sub/deep2.txt'),
        (name: 'ok1.txt', relativePath: 'a/b/c/ok1.txt'),
        (name: 'ok2.txt', relativePath: 'a/b/ok2.txt'),
        (name: 'over1.txt', relativePath: 'a/over1.txt'),
        (name: 'over2.txt', relativePath: 'a/over2.txt'),
      ];

      final result =
          collectPickedFolderUploads<({String name, String relativePath})>(
            itemCount: items.length,
            itemAt: (i) => items[i],
            nameOf: (item) => item.name,
            relativePathOf: (item) => item.relativePath,
            maxDepth: 3,
            maxFiles: 2,
            toPendingUpload: (item, relativeDir, name) => PendingUpload(
              relativeDir: relativeDir,
              name: name,
              build: () async => null,
            ),
          );

      expect(result.uploads.map((u) => '${u.relativeDir}|${u.name}'), [
        'a/b/c|ok1.txt',
        'a/b|ok2.txt',
      ]);
      expect(result.skippedUnreadable, 3);
      expect(result.skippedTooDeep, 1);
      expect(result.skippedOverLimit, 2);
      expect(result.truncated, isTrue);
      expect(
        uploadSkipNote(result),
        'Skipped 2 files over the 2-file limit; '
        'Skipped 1 folders nested deeper than 3 levels; '
        'Skipped 3 unreadable items',
      );
    });
  });

  group('confirmation and report copy', () {
    test('formats counts and large upload confirmation copy', () {
      expect(formatUploadCount(44), '44');
      expect(formatUploadCount(2000), '2,000');
      expect(formatUploadCount(51204), '51,204');
      expect(largeUploadConfirmTitle(51204), 'Upload 51,204 files?');

      final plain = DropFlattenResult(
        uploads: List.generate(
          51204,
          (i) => PendingUpload(
            relativeDir: '',
            name: 'f$i.jpg',
            build: () async => null,
          ),
        ),
      );
      expect(
        largeUploadConfirmBody(plain),
        'This can take several hours. You can cancel at any time.',
      );

      final capped = DropFlattenResult(
        uploads: plain.uploads,
        truncated: true,
        skippedOverLimit: 1200,
        maxFiles: 51204,
      );
      expect(
        largeUploadConfirmBody(capped),
        'Skipped 1,200 files over the 51,204-file limit.\n\n'
        'This can take several hours. You can cancel at any time.',
      );
    });

    test(
      'uploadBatchReport reports cancel with not-attempted count and note',
      () {
        expect(
          uploadBatchReport(
            const UploadBatchResult(
              total: 51204,
              completed: 44,
              failed: 0,
              cancelled: true,
              note: 'Skipped 2 folders nested deeper than 16 levels',
            ),
          ),
          'Upload canceled — 44 of 51,204 uploaded, 51,160 not attempted — '
          'Skipped 2 folders nested deeper than 16 levels',
        );
        expect(
          uploadBatchReport(
            const UploadBatchResult(total: 51204, completed: 51204, failed: 0),
          ),
          'Uploaded 51,204 files',
        );
      },
    );
  });

  group('groupByRelativeDir', () {
    test('one group per directory, in encounter order', () {
      final result = flatten([
        dir('photos', [
          dir('2024', [file('a.jpg'), file('b.jpg')]),
          file('cover.png'),
        ]),
      ]);

      final grouped = groupByRelativeDir(result.uploads);

      expect(grouped.keys, ['photos/2024', 'photos']);
      expect(grouped['photos/2024'], hasLength(2));
      expect(grouped['photos'], hasLength(1));
    });
  });
}

final _bytes = Uint8List.fromList([1, 2, 3]);
