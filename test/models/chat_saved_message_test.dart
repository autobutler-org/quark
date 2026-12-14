// cspell:ignore AQID
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_message.dart';

/// A saved-list entry and a page's `saved` flag as the Quark sends them
/// (#3562).
void main() {
  test('reads a saved entry with its message, still encrypted', () {
    final entry = ChatSavedMessage.fromJson({
      'id': 4,
      'savedAt': '2026-12-14T10:00:00Z',
      'message': {
        'id': 9,
        'channelId': 2,
        'authorId': 3,
        'keyVersion': 1,
        'ciphertext': 'AQID',
        'createdAt': '2026-12-13T09:00:00Z',
        'rootId': 7,
      },
    });
    expect(entry.id, 4);
    expect(entry.savedAt, DateTime.utc(2026, 12, 14, 10));
    expect(entry.message.id, 9);
    expect(entry.message.rootId, 7);
    expect(entry.message.ciphertext, [1, 2, 3]);
  });

  test('a page marks what is saved, and an event never does', () {
    Map<String, dynamic> row({bool? saved}) => {
      'id': 1,
      'channelId': 2,
      'authorId': 3,
      'keyVersion': 1,
      'ciphertext': 'AQID',
      'createdAt': '2026-12-13T09:00:00Z',
      'saved': ?saved,
    };
    expect(ChatMessage.fromJson(row(saved: true)).saved, isTrue);
    expect(ChatMessage.fromJson(row()).saved, isFalse);
    expect(ChatMessage.fromJson(row(saved: true)).copyWith().saved, isTrue);
  });
}
