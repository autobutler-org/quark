import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/chat_search_storage_io.dart';

import '../support/secure_storage.dart';

/// The chat search index's file and key on native (#2429).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const host = 'https://quark.local';
  late Directory root;
  late Map<String, String> keystore;
  late IoChatSearchStorage storage;

  setUp(() {
    root = Directory.systemTemp.createTempSync('chat_search');
    keystore = {};
    mockSecureStorage(keystore);
    storage = IoChatSearchStorage(root: () async => root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  final bytes = Uint8List.fromList([1, 2, 3]);

  test('reads back what it wrote, under a name that hides the host', () async {
    expect(await storage.readKey(host), isNull);
    expect(await storage.read(host), isNull);
    await storage.writeKey(host, 'k');
    await storage.write(host, bytes);

    expect(await storage.readKey(host), 'k');
    expect(await storage.read(host), bytes);
    expect(await storage.read('https://other.local'), isNull);
    final names = root.listSync().map((f) => f.path.split('/').last);
    expect(names, hasLength(1));
    expect(names.single, isNot(contains('quark')));
  });

  test('forgetting deletes the key and the file, and later writes', () async {
    await storage.writeKey(host, 'k');
    final writing = storage.write(host, bytes);
    await storage.forget(host);
    await writing;
    await storage.write(host, bytes);
    expect(keystore, isEmpty);
    expect(root.listSync(), isEmpty);

    await storage.writeKey(host, 'k2');
    await storage.write(host, bytes);
    expect(await storage.read(host), bytes);
  });

  test('a directory that cannot be used is no error', () async {
    final broken = IoChatSearchStorage(
      root: () async => throw const FileSystemException('no'),
    );
    await broken.write(host, bytes);
    expect(await broken.read(host), isNull);
    await broken.forget(host);
  });
}
