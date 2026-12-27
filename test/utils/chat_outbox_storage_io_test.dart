import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/chat_outbox_storage_io.dart';

void main() {
  test(
    'IoChatOutboxStorage persists atomically, manages staged attachments, shreds key before file on forget, and wipes host',
    () async {
      final root = await Directory.systemTemp.createTemp('quark_outbox_test_');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });

      final secrets = <String, String>{};
      final ops = <String>[];
      int? reportedFreeBytes = 256 << 20;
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
        queryFreeSpace: (_) async => reportedFreeBytes,
      );

      expect(storage.isWeb, isFalse);
      expect(await storage.availableSpaceBytes(), 256 << 20);
      reportedFreeBytes = 1024;
      expect(await storage.availableSpaceBytes(), 1024);

      const host = 'https://quark.local';
      await storage.writeKey(host, 7, 'secret-a');
      expect(await storage.readKey(host, 7), 'secret-a');

      final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      expect(await storage.write(host, 7, bytes), isTrue);
      expect(await storage.read(host, 7), bytes);

      // Stage an attachment atomically and verify offset streaming + listing.
      final attId = 'ab' * 32;
      final attBytes = Uint8List.fromList(List.generate(30, (i) => i));
      expect(
        await storage.writeAttachment(
          host,
          7,
          attId,
          Stream.fromIterable([attBytes.sublist(0, 12), attBytes.sublist(12)]),
        ),
        isTrue,
      );
      expect(await storage.attachmentSize(host, 7, attId), 30);
      expect(await storage.listAttachmentIds(host, 7), [attId]);

      final resumedStream = await storage.openAttachment(
        host,
        7,
        attId,
        start: 10,
      );
      expect(resumedStream, isNotNull);
      final resumed = [await for (final chunk in resumedStream!) ...chunk];
      expect(resumed, attBytes.sublist(10));

      // No leftover .tmp files after atomic renames.
      final files = await root
          .list(recursive: true)
          .where((e) => e is File)
          .map((e) => e.path)
          .toList();
      expect(files.where((p) => p.endsWith('.tmp')), isEmpty);

      // deleteAttachment removes only that staged file.
      await storage.deleteAttachment(host, 7, attId);
      expect(await storage.attachmentSize(host, 7, attId), isNull);
      expect(await storage.openAttachment(host, 7, attId), isNull);
      expect(await storage.listAttachmentIds(host, 7), isEmpty);

      // Re-stage an attachment to verify forget wipes both outbox.bin and
      // staged attachments after shredding the keystore secret.
      expect(
        await storage.writeAttachment(host, 7, attId, Stream.value(attBytes)),
        isTrue,
      );
      await storage.forget(host, 7);
      expect(secrets, isEmpty);
      expect(await storage.read(host, 7), isNull);
      expect(await storage.attachmentSize(host, 7, attId), isNull);
      expect(await storage.write(host, 7, bytes), isFalse);
      expect(
        await storage.writeAttachment(host, 7, attId, Stream.value(attBytes)),
        isFalse,
      );
      expect(ops.last, 'deleteKey:chat_outbox_key:$host:7');

      // forgetHost wipes every user and attachment under that host.
      await storage.writeKey(host, 7, 'secret-a2');
      await storage.writeKey(host, 9, 'secret-b');
      expect(await storage.write(host, 7, bytes), isTrue);
      expect(await storage.write(host, 9, bytes), isTrue);
      expect(
        await storage.writeAttachment(host, 9, attId, Stream.value(attBytes)),
        isTrue,
      );

      await storage.forgetHost(host);
      expect(secrets, isEmpty);
      expect(await storage.read(host, 7), isNull);
      expect(await storage.read(host, 9), isNull);
      expect(await storage.attachmentSize(host, 9, attId), isNull);
    },
  );

  // build-windows runs this file on Windows, where `df` does not exist (#5670).
  test('IoChatOutboxStorage reads the real free space on a desktop', () async {
    final root = await Directory.systemTemp.createTemp('quark_outbox_test_');
    addTearDown(() => root.delete(recursive: true));

    final storage = IoChatOutboxStorage(root: () async => root);

    expect(await storage.availableSpaceBytes(), greaterThan(0));
  });

  test('IoChatOutboxStorage.parseDfAvailableBytes parses POSIX df -kP', () {
    const sample =
        'Filesystem     1024-blocks      Used Available Capacity Mounted on\n'
        '/dev/nvme0n1p2   487654321 200000000 262144000      44% /\n';
    expect(IoChatOutboxStorage.parseDfAvailableBytes(sample), 262144000 * 1024);
    expect(IoChatOutboxStorage.parseDfAvailableBytes('bad output'), isNull);
  });
}
