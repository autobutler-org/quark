import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/chat_read_cache_storage_io.dart';

/// The chat read cache's files and key on native (#5430).
void main() {
  const host = 'https://quark.local';
  late Directory root;
  late Map<String, String> keystore;
  late IoChatReadCacheStorage storage;

  setUp(() {
    root = Directory.systemTemp.createTempSync('chat_cache');
    keystore = {};
    storage = IoChatReadCacheStorage(
      root: () async => root,
      readSecret: (key) async => keystore[key],
      writeSecret: (key, value) async => keystore[key] = value,
      deleteSecret: (key) async => keystore.remove(key),
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  final bytes = Uint8List.fromList([1, 2, 3]);

  test('reads back what it wrote, under a name that hides the host', () async {
    expect(await storage.readKey(host, 7), isNull);
    expect(await storage.read(host, 7, 'window_4'), isNull);
    await storage.writeKey(host, 7, 'k');
    await storage.write(host, 7, 'window_4', bytes);

    expect(await storage.readKey(host, 7), 'k');
    expect(await storage.read(host, 7, 'window_4'), bytes);
    expect(await storage.read(host, 8, 'window_4'), isNull);
    expect(await storage.read('https://other.local', 7, 'window_4'), isNull);
    final listed = await storage.list(host, 7);
    expect(listed.single.name, 'window_4');
    expect(listed.single.bytes, 3);
    final paths = root.listSync(recursive: true).map((f) => f.path);
    expect(paths.where((p) => p.contains('quark')), isEmpty);
    expect(paths.where((p) => p.endsWith('.tmp')), isEmpty);
  });

  test('a name that could leave the directory is refused', () async {
    await storage.writeKey(host, 7, 'k');
    await storage.write(host, 7, '../../escape_1', bytes);
    expect(await storage.read(host, 7, '../../escape_1'), isNull);
    expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('deleting one file leaves the others', () async {
    await storage.writeKey(host, 7, 'k');
    await storage.write(host, 7, 'window_4', bytes);
    await storage.write(host, 7, 'keys_4', bytes);
    await storage.delete(host, 7, 'window_4');
    await storage.delete(host, 7, 'window_9');

    expect((await storage.list(host, 7)).map((f) => f.name), ['keys_4']);
  });

  test('forgetting deletes the key and the files, and later writes', () async {
    await storage.writeKey(host, 7, 'k');
    final writing = storage.write(host, 7, 'window_4', bytes);
    await storage.forget(host, 7);
    await writing;
    await storage.write(host, 7, 'window_4', bytes);
    expect(keystore, isEmpty);
    expect(await storage.list(host, 7), isEmpty);

    await storage.writeKey(host, 7, 'k2');
    await storage.write(host, 7, 'window_4', bytes);
    expect(await storage.read(host, 7, 'window_4'), bytes);
  });

  test('forgetting a Quark deletes every account under it only', () async {
    for (final (h, user) in [(host, 7), (host, 8), ('https://b.local', 7)]) {
      await storage.writeKey(h, user, 'k');
      await storage.write(h, user, 'channels_0', bytes);
    }
    await storage.forgetHost(host);

    expect(keystore.keys, ['chat_cache_key:https://b.local:7']);
    expect(await storage.read(host, 7, 'channels_0'), isNull);
    expect(await storage.read(host, 8, 'channels_0'), isNull);
    expect(await storage.read('https://b.local', 7, 'channels_0'), bytes);
  });

  test('a directory that cannot be used is no error', () async {
    final broken = IoChatReadCacheStorage(
      root: () async => throw const FileSystemException('no'),
      readSecret: (key) async => null,
      writeSecret: (key, value) async {},
      deleteSecret: (key) async {},
    );
    await broken.write(host, 7, 'window_4', bytes);
    expect(await broken.read(host, 7, 'window_4'), isNull);
    expect(await broken.list(host, 7), isEmpty);
    await broken.delete(host, 7, 'window_4');
    await broken.forget(host, 7);
    await broken.forgetHost(host);
  });
}
