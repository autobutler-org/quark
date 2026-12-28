import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_messages_service.dart';

/// Downloads [file] from channel [channelId] and decrypts it one chunk at a
/// time.
///
/// Nothing is buffered into one list. The caller writes the chunks out. The
/// file key stays alive until the stream finishes or is canceled. A null
/// [crypto] is chat being locked, which is an error.
Stream<List<int>> openChatAttachment(
  ChatOpenAttachment file, {
  required int channelId,
  required ChatCrypto? crypto,
  Future<Stream<List<int>>> Function(int channelId, String id) getAttachment =
      ChatMessagesService.getAttachment,
}) async* {
  if (crypto == null) throw StateError('chat is locked');
  final sealed = await getAttachment(channelId, file.id);
  final key = crypto.sodium.secureCopy(file.key);
  try {
    yield* crypto.openAttachment(
      key: key,
      noncePrefix: file.nonce,
      input: sealed,
      totalBytes: file.size,
    );
  } finally {
    key.dispose();
  }
}
