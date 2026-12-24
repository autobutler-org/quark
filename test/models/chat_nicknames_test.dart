import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_nicknames.dart';

/// What an account is called in chat (#5386), and that nothing here can name
/// one behind an alias.
void main() {
  final nicknames = ChatNicknames([
    (userId: 7, username: 'ada', nickname: 'Annie Lee'),
    (userId: 8, username: 'bob', nickname: 'Bobby'),
  ]);
  const ada = ChatMemberUser(id: 7, username: 'ada');
  const cy = ChatMemberUser(id: 9, username: 'cy');

  test('a nickname stands in for the username, which stays beside it', () {
    expect(nicknames.nameOf(ada), 'Annie Lee');
    expect(nicknames.accountNameOf(ada), 'ada');
    expect(nicknames.nameOf(cy), 'cy');
    expect(nicknames.accountNameOf(cy), isNull);
    expect(nicknames.pickerName(7, 'ada'), 'Annie Lee (ada)');
    expect(nicknames.pickerName(9, 'cy'), 'cy');
    expect(ChatNicknames.none.nameOf(ada), 'ada');
  });

  test('an alias wins, for a viewer who sees the account and one who '
      'does not', () {
    const seen = ChatMemberUser(
      id: 7,
      username: 'ada',
      pseudonymId: -70,
      alias: 'Fox',
    );
    const hidden = ChatMemberUser(
      id: -70,
      username: 'Fox',
      pseudonymId: -70,
      alias: 'Fox',
    );
    expect(nicknames.nameOf(seen), 'Fox');
    expect(nicknames.accountNameOf(seen), 'ada');
    expect(nicknames.nameOf(hidden), 'Fox');
    expect(nicknames.accountNameOf(hidden), isNull);
    expect(
      nicknames.mentionLabels(const [
        ChatMember(
          userId: 7,
          name: 'ada',
          permissions: {},
          pseudonymId: -70,
          alias: 'Fox',
        ),
      ]),
      isEmpty,
    );
  });

  test('labels mentions of members, alone or in a group', () {
    expect(
      nicknames.mentionLabels(const [
        ChatMember(userId: 7, name: 'ada', permissions: {}),
        ChatMember(
          groupId: 1,
          name: 'everyone',
          permissions: {},
          users: [
            ChatMemberUser(id: 8, username: 'bob'),
            cy,
          ],
        ),
      ]),
      {'ada': 'Annie Lee', 'bob': 'Bobby'},
    );
  });

  test('swaps the mentions in a line both ways', () {
    expect(
      nicknames.inText('@ADA. ask @bob, not @bob.smith or a@bob'),
      '@Annie Lee. ask @Bobby, not @bob.smith or a@bob',
    );
    expect(nicknames.toUsernames('for @annie lee'), 'for @ada');
    expect(ChatNicknames.none.inText('@ada'), '@ada');
  });
}
