import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_channel_keys.dart';

/// The channel key wire shapes (#5244).
void main() {
  test('a pending grant from a Quark older than #5244 parses without the '
      'X-Wing key', () {
    final pending = ChatPendingGrants.fromJson({
      'pending': [
        {'version': 1, 'userId': 8, 'boxPublicKey': 'AAAA'},
      ],
      'currentVersion': 1,
    });

    expect(pending.pending.single.userId, 8);
    expect(pending.pending.single.kemPublicKey, isNull);
  });
}
