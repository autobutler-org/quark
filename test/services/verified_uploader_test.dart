import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/services/verified_uploader.dart';
import 'package:quark/utils/upload_session_record.dart';

import '../support/computer_backup_fakes.dart';

/// Replacing the copy the Quark has with a changed file (#5575), against the
/// server's rules for `baseSha256` (#5576).
void main() {
  late FakeQuark quark;
  late InMemoryUploadSessionStore sessions;

  setUp(() {
    quark = FakeQuark()..files['docs/a.txt'] = 'old';
    sessions = InMemoryUploadSessionStore();
  });

  Future<String> send(String content, {String? base}) =>
      VerifiedUploader(
        client: quark,
        sessions: sessions,
        chunkSizeBytes: 4,
        chunkRetryBackoff: Duration.zero,
      ).send(
        source: FakeSource(content),
        rootDir: 'docs',
        fileName: 'a.txt',
        sha256: fakeHash(content),
        baseSha256: base,
        shouldStop: () => false,
      );

  Matcher fails(UploadFailure reason) =>
      throwsA(isA<UploadFailed>().having((e) => e.reason, 'reason', reason));

  test('replaces the copy it names', () async {
    expect(await send('brand new', base: fakeHash('old')), 'docs/a.txt');
    expect(quark.files, {'docs/a.txt': 'brand new'});
    expect(quark.created.single.conflict, UploadConflictChoice.replace);
  });

  test('without one, keeps both', () async {
    expect(await send('brand new'), 'docs/a_(1).txt');
    expect(quark.files['docs/a.txt'], 'old');
  });

  test('says when the copy is another one, before or after sending', () async {
    await expectLater(
      send('brand new', base: fakeHash('older')),
      fails(UploadFailure.baseChanged),
    );
    quark.beforeLanding = () => quark.files['docs/a.txt'] = 'edited';
    await expectLater(
      send('brand new', base: fakeHash('old')),
      fails(UploadFailure.baseChanged),
    );
    expect(quark.files, {'docs/a.txt': 'edited'});
  });

  test('keeps the session when the old copy could not be kept', () async {
    quark.cannotKeep = true;
    await expectLater(
      send('new', base: fakeHash('old')),
      fails(UploadFailure.notKept),
    );
    expect(quark.files, {'docs/a.txt': 'old'});

    quark.cannotKeep = false;
    await send('new', base: fakeHash('old'));
    expect(quark.files, {'docs/a.txt': 'new'});
    expect(quark.created, hasLength(1));
  });
}
