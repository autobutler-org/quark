import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/document_draft.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/utils/document_draft_config.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/document_draft_store_io.dart';
import 'package:quark/utils/document_draft_store_memory.dart';
import 'package:sodium/sodium_sumo.dart';

const _host = 'https://quark.local';
const _other = 'https://other.local';
const _path = 'letters/Resignation.qdoc';

final _start = DateTime(2026, 12, 24, 15);

DocumentDraft _draft({
  String text = 'dear all',
  String path = _path,
  String? serial,
  String? base = 'abc123',
  DateTime? writtenAt,
}) => DocumentDraft(
  path: path,
  serial: serial,
  baseSha256: base,
  bytes: Uint8List.fromList(text.codeUnits),
  writtenAt: writtenAt ?? _start,
);

Future<String?> _text(
  DocumentDraftStore store, {
  String host = _host,
  String account = 'ada',
  String path = _path,
  String? serial,
}) async {
  final draft = await store.read(host, account, path: path, serial: serial);
  return draft == null ? null : String.fromCharCodes(draft.bytes);
}

/// #5390: what both the native and the web store promise the editor.
void _sharedContract(DocumentDraftStore Function(DateTime Function()) create) {
  late DateTime now;
  late DocumentDraftStore store;

  setUp(() {
    now = _start;
    store = create(() => now);
  });

  test('reads back everything a draft holds', () async {
    expect(await _text(store), isNull);
    expect(await store.write(_host, 'ada', _draft(serial: 'USB1')), isTrue);

    final draft = await store.read(_host, 'ada', path: _path, serial: 'USB1');
    expect(draft!.path, _path);
    expect(draft.serial, 'USB1');
    expect(draft.baseSha256, 'abc123');
    expect(draft.writtenAt, _start);
    expect(String.fromCharCodes(draft.bytes), 'dear all');
  });

  test('a draft may not know the copy it started from', () async {
    await store.write(_host, 'ada', _draft(base: null));
    final draft = await store.read(_host, 'ada', path: _path);
    expect(draft!.baseSha256, isNull);
    expect(draft.serial, isNull);
  });

  test('keeps the latest draft of each document', () async {
    await store.write(_host, 'ada', _draft(text: 'one'));
    await store.write(_host, 'ada', _draft(text: 'two'));
    await store.write(_host, 'ada', _draft(text: 'usb', serial: 'USB1'));
    await store.write(_host, 'ada', _draft(text: 'b', path: 'b.qdoc'));

    expect(await _text(store), 'two');
    expect(await _text(store, serial: 'USB1'), 'usb');
    expect(await _text(store, path: 'b.qdoc'), 'b');
    expect(await _text(store, host: _other), isNull);
    expect(await _text(store, account: 'grace'), isNull);
  });

  test('removes one draft', () async {
    await store.write(_host, 'ada', _draft());
    await store.write(_host, 'ada', _draft(text: 'b', path: 'b.qdoc'));

    expect(await store.remove(_host, 'ada', path: _path), isTrue);
    expect(await store.remove(_host, 'ada', path: _path), isTrue);

    expect(await _text(store), isNull);
    expect(await _text(store, path: 'b.qdoc'), 'b');
  });

  test('a write after a sign-out is dropped until the next sign-in', () async {
    await store.write(_host, 'ada', _draft());
    final forgotten = store.forgetAccount(_host, 'ada');
    final late = store.write(_host, 'ada', _draft(text: 'late'));
    await forgotten;

    expect(await late, isFalse);
    expect(await _text(store), isNull);

    await store.openAccount(_host, 'ada');
    expect(await _text(store), isNull);
    expect(await store.write(_host, 'ada', _draft(text: 'new')), isTrue);
    expect(await _text(store), 'new');
  });

  test('another account signing in erases the drafts before it', () async {
    await store.write(_host, 'ada', _draft());
    await store.write(_other, 'ada', _draft(text: 'elsewhere'));

    await store.openAccount(_host, 'grace');

    expect(await _text(store), isNull);
    expect(await store.write(_host, 'ada', _draft()), isFalse);
    expect(await store.write(_host, 'grace', _draft(text: 'hers')), isTrue);
    expect(await _text(store, account: 'grace'), 'hers');
    expect(await _text(store, host: _other), 'elsewhere');
  });

  test('the same account signing in again keeps its drafts', () async {
    await store.write(_host, 'ada', _draft());
    await store.openAccount(_host, 'ada');
    expect(await _text(store), 'dear all');
  });

  test('forgetting a Quark erases only its drafts', () async {
    await store.write(_host, 'ada', _draft());
    await store.write(_other, 'ada', _draft(text: 'elsewhere'));

    await store.forgetHost(_host);

    expect(await _text(store), isNull);
    expect(await store.write(_host, 'ada', _draft()), isFalse);
    expect(await _text(store, host: _other), 'elsewhere');
  });

  test('drafts follow a Quark to its new address', () async {
    await store.write(_host, 'ada', _draft(serial: 'USB1'));
    await store.openAccount(_host, 'ada');

    await store.moveHost(_host, _other);

    expect(await _text(store, serial: 'USB1'), isNull);
    expect(await _text(store, host: _other, serial: 'USB1'), 'dear all');
    expect(await store.write(_host, 'ada', _draft()), isFalse);
    expect(await store.write(_other, 'grace', _draft()), isFalse);
    expect(await store.write(_other, 'ada', _draft()), isTrue);
  });

  test('a document over the size limit keeps its earlier draft', () async {
    await store.write(_host, 'ada', _draft());
    final big = DocumentDraft(
      path: _path,
      bytes: Uint8List(DocumentDraftConfig.maxDraftBytes + 1),
      writtenAt: _start,
    );
    expect(await store.write(_host, 'ada', big), isFalse);
    expect(await _text(store), 'dear all');
  });

  test('the oldest drafts go once all of them pass the total', () async {
    final count =
        DocumentDraftConfig.maxTotalBytes ~/ DocumentDraftConfig.maxDraftBytes;
    for (var i = 0; i < count; i++) {
      await store.write(
        _host,
        'ada',
        DocumentDraft(
          path: '$i.qdoc',
          bytes: Uint8List(DocumentDraftConfig.maxDraftBytes - 1024),
          writtenAt: _start.add(Duration(minutes: i)),
        ),
      );
    }
    expect(await store.read(_host, 'ada', path: '0.qdoc'), isNotNull);

    now = _start.add(Duration(minutes: count));
    await store.write(
      _host,
      'ada',
      DocumentDraft(
        path: 'last.qdoc',
        bytes: Uint8List(DocumentDraftConfig.maxDraftBytes),
        writtenAt: now,
      ),
    );
    expect(await store.read(_host, 'ada', path: '0.qdoc'), isNull);
    expect(await store.read(_host, 'ada', path: 'last.qdoc'), isNotNull);
  });

  test('a draft past the age limit is gone, swept or read', () async {
    await store.write(_host, 'ada', _draft());
    now = _start.add(DocumentDraftConfig.maxAge);
    await store.sweep();
    expect(await _text(store), 'dear all');

    now = now.add(const Duration(minutes: 1));
    expect(await _text(store), isNull);
    now = _start;
    expect(await _text(store), isNull);

    await store.write(_host, 'ada', _draft());
    now = _start.add(DocumentDraftConfig.maxAge + const Duration(minutes: 1));
    await store.sweep();
    now = _start;
    expect(await _text(store), isNull);
  });
}

void main() {
  late SodiumSumo sodium;
  late Directory root;
  late Map<String, String> keystore;
  late List<String> deletes;
  var keystoreFails = false;

  setUpAll(() async => sodium = (await AccountCrypto.load()).sodium);

  setUp(() {
    root = Directory.systemTemp.createTempSync('document_drafts');
    keystore = {};
    deletes = [];
    keystoreFails = false;
  });
  tearDown(() => root.deleteSync(recursive: true));

  void checkKeystore() {
    if (keystoreFails) throw PlatformException(code: 'locked');
  }

  /// A new one stands for the app after a restart.
  IoDocumentDraftStore open([DateTime Function()? now]) => IoDocumentDraftStore(
    root: () async => root,
    readSecret: (key) async {
      checkKeystore();
      return keystore[key];
    },
    writeSecret: (key, value) async {
      checkKeystore();
      keystore[key] = value;
    },
    deleteSecret: (key) async {
      deletes.add('$key files=${root.listSync(recursive: true).length}');
      checkKeystore();
      keystore.remove(key);
    },
    sodium: () async => sodium,
    now: now ?? () => _start,
  );

  List<File> files() =>
      root.listSync(recursive: true).whereType<File>().toList();

  group('in memory', () {
    _sharedContract((now) => MemoryDocumentDraftStore(now: now));
  });

  group('on disk', () {
    _sharedContract((now) => open(now));

    test('a draft survives a restart', () async {
      await open().write(_host, 'ada', _draft());
      final draft = await open().read(_host, 'ada', path: _path);
      expect(String.fromCharCodes(draft!.bytes), 'dear all');
      expect(draft.baseSha256, 'abc123');
    });

    test('neither file names nor contents nor key names give anything '
        'away', () async {
      // None of these can be written in hex, so a hash never holds one.
      const username = 'zoe-w';
      await open().write(_host, username, _draft(serial: 'USB1'));

      final onDisk = files().single;
      final seen = [
        onDisk.path.substring(root.path.length),
        String.fromCharCodes(onDisk.readAsBytesSync()),
        ...keystore.keys,
      ].join(' ');
      for (final secret in ['Resignation', username, 'quark.local', 'USB1']) {
        expect(seen, isNot(contains(secret)));
      }
      expect(seen, isNot(contains('dear all')));
    });

    test('the same document has another name under another key', () async {
      await open().write(_host, 'ada', _draft());
      await open().write(_other, 'ada', _draft());
      final names = files().map((f) => f.uri.pathSegments.last).toSet();
      expect(names, hasLength(2));
      expect(keystore.values.toSet(), hasLength(2));
    });

    final damage = <String, List<int> Function(Uint8List)>{
      'flipped': (bytes) => [...bytes]..[bytes.length ~/ 2] ^= 1,
      'truncated': (bytes) => bytes.sublist(0, bytes.length - 5),
      'cut to a stub': (bytes) => bytes.sublist(0, 3),
      'empty': (_) => const [],
    };
    for (final MapEntry(key: name, value: harm) in damage.entries) {
      test('a $name draft reads as none and is deleted', () async {
        final store = open();
        await store.write(_host, 'ada', _draft());
        final file = files().single;
        file.writeAsBytesSync(harm(file.readAsBytesSync()));

        expect(await _text(store), isNull);
        expect(files(), isEmpty);
        expect(await store.write(_host, 'ada', _draft(text: 'new')), isTrue);
        expect(await _text(store), 'new');
      });
    }

    test('a draft put in the place of another does not open', () async {
      final store = open();
      await store.write(_host, 'ada', _draft(text: 'a', path: 'a.qdoc'));
      final a = files().single;
      await store.write(_host, 'ada', _draft(text: 'b', path: 'b.qdoc'));
      final b = files().firstWhere((f) => f.path != a.path);
      a.copySync(b.path);

      expect(await _text(store, path: 'b.qdoc'), isNull);
      expect(await _text(store, path: 'a.qdoc'), 'a');
    });

    test('a draft copied to another account or Quark does not open, even with '
        'the same key', () async {
      final store = open();
      await store.write(_host, 'ada', _draft());
      final original = files().single;
      final key = keystore.values.single;
      await store.write(_host, 'grace', _draft(text: 'hers'));
      await store.write(_other, 'ada', _draft(text: 'elsewhere'));
      final name = original.uri.pathSegments.last;
      for (final file in files().where((f) => f.path != original.path)) {
        original.copySync('${file.parent.path}/$name');
        file.deleteSync();
      }
      keystore.updateAll((_, _) => key);

      final restarted = open();
      expect(await _text(restarted, account: 'grace'), isNull);
      expect(await _text(restarted, host: _other), isNull);
      expect(await _text(restarted), 'dear all');
    });

    test('a keystore that cannot be read loses nothing', () async {
      await open().write(_host, 'ada', _draft());

      keystoreFails = true;
      final locked = open();
      expect(await _text(locked), isNull);
      expect(await locked.write(_host, 'ada', _draft(text: 'x')), isFalse);
      expect(await locked.remove(_host, 'ada', path: _path), isFalse);
      await locked.sweep();
      expect(files(), hasLength(1));

      keystoreFails = false;
      expect(await _text(locked), 'dear all');
    });

    test('a saved document drops its draft though the keystore stopped '
        'answering', () async {
      final store = open();
      await store.write(_host, 'ada', _draft());
      keystoreFails = true;
      expect(await store.remove(_host, 'ada', path: _path), isTrue);
      expect(files(), isEmpty);
    });

    test('a lost or malformed key reads as no draft, and a new draft gets a '
        'new key', () async {
      await open().write(_host, 'ada', _draft());
      for (final lost in [null, 'not base64!', 'AAAA']) {
        final name = keystore.keys.firstOrNull;
        if (lost == null) {
          keystore.clear();
        } else {
          keystore[name!] = lost;
        }
        final store = open();
        expect(await _text(store), isNull);
        expect(await store.write(_host, 'ada', _draft(text: 'new')), isTrue);
        expect(await _text(open()), 'new');
      }
    });

    test('erasing deletes the key before the files', () async {
      final store = open();
      await store.write(_host, 'ada', _draft());
      await store.forgetAccount(_host, 'ada');

      expect(deletes.single, endsWith('files=3'));
      expect(keystore, isEmpty);
      expect(files(), isEmpty);
    });

    test('forgetting a Quark after a restart finds every account', () async {
      await open().write(_host, 'ada', _draft());
      await open().write(_host, 'grace', _draft());
      await open().forgetHost(_host);
      expect(keystore, isEmpty);
      expect(files(), isEmpty);
    });

    test('files go though the key could not be deleted', () async {
      final store = open();
      await store.write(_host, 'ada', _draft());
      keystoreFails = true;
      await store.forgetHost(_host);
      expect(files(), isEmpty);
    });

    test('a move leaves no key or file behind for the old address', () async {
      await open().write(_host, 'ada', _draft());
      await open().moveHost(_host, _other);
      expect(keystore, hasLength(1));
      expect(files(), hasLength(1));
      expect(await _text(open(), host: _other), 'dear all');
    });

    test('a write cut short is swept and never read', () async {
      final store = open();
      await store.write(_host, 'ada', _draft());
      final half = File('${files().single.path}.tmp')..writeAsBytesSync([1, 2]);

      expect(await _text(store), 'dear all');
      await store.sweep();
      expect(half.existsSync(), isFalse);
      expect(await _text(store), 'dear all');
    });

    test('a disk that fails is reported, not thrown', () async {
      final erased = <String>[];
      final store = IoDocumentDraftStore(
        root: () async => throw const FileSystemException('no disk'),
        readSecret: (key) async => null,
        writeSecret: (_, _) async {},
        deleteSecret: (key) async => erased.add(key),
        sodium: () async => sodium,
      );
      expect(await store.write(_host, 'ada', _draft()), isFalse);
      expect(await _text(store), isNull);
      await store.openAccount(_host, 'grace');
      await store.forgetAccount(_host, 'grace');
      expect(erased, hasLength(1), reason: 'the key goes all the same');
      await store.forgetHost(_host);
      await store.moveHost(_host, _other);
      await store.sweep();
    });
  });
}
