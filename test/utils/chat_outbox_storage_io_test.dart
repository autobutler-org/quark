import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/chat_outbox_storage_io.dart';

void main() {
  test(
    'IoChatOutboxStorage persists atomically, shreds key before file on forget, and wipes host',
    () async {
      final root = await Directory.systemTemp.createTemp('quark_outbox_test_');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });

      final secrets = <String, String>{};
      final ops = <String>[];
      final storage = IoChatOutboxStorage(
        root: () async => root,
        readSecret: (key) async => secrets[key],
        writeSecret: (key, value) async {
          ops.add('writeKey:$key');
          secrets[key] = value;
        },
        deleteSecret: (key) async {
          ops.add('deleteKey:$key');
          secrets.remove(key);
        },
      );

      expect(storage.isWeb, isFalse);

      const host = 'https://quark.local';
      await storage.writeKey(host, 7, 'secret-a');
      expect(await storage.readKey(host, 7), 'secret-a');

      final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      expect(await storage.write(host, 7, bytes), isTrue);
      expect(await storage.read(host, 7), bytes);

      // No leftover .tmp file after atomic rename.
      final files = await root
          .list(recursive: true)
          .where((e) => e is File)
          .map((e) => e.path)
          .toList();
      expect(files, hasLength(1));
      expect(files.single.endsWith('/7/outbox.bin'), isTrue);

      // forget deletes the keystore secret first, then removes the file, and
      // refuses further writes until writeKey runs again.
      await storage.forget(host, 7);
      expect(secrets, isEmpty);
      expect(await storage.read(host, 7), isNull);
      expect(await storage.write(host, 7, bytes), isFalse);
      expect(ops.last, 'deleteKey:chat_outbox_key:$host:7');

      // forgetHost wipes every user under that host.
      await storage.writeKey(host, 7, 'secret-a2');
      await storage.writeKey(host, 9, 'secret-b');
      expect(await storage.write(host, 7, bytes), isTrue);
      expect(await storage.write(host, 9, bytes), isTrue);

      await storage.forgetHost(host);
      expect(secrets, isEmpty);
      expect(await storage.read(host, 7), isNull);
      expect(await storage.read(host, 9), isNull);
    },
  );
}
