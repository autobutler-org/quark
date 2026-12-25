import 'package:quark/models/chat_channel.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The nicknames people chose for chat (#5386), and the one place that decides
/// what an account is called there: its alias in an anonymous channel, else
/// its nickname, else its username.
///
/// An alias always wins and a pseudonym, being negative, has no nickname, so
/// nothing here names an account behind an alias. Text in an anonymous channel
/// has to go through [none]: an alias may be spelled like a username.
///
/// Only what is drawn changes. Messages, member rows and events keep the
/// username, and so do safety numbers and identity warnings.
class ChatNicknames {
  /// Nicknames from what the Quark lists.
  ChatNicknames(
    Iterable<({int userId, String username, String nickname})> entries,
  ) : _byId = {for (final e in entries) e.userId: e.nickname},
      _byUsername = {for (final e in entries) e.username: e.nickname};

  const ChatNicknames._none() : _byId = const {}, _byUsername = const {};

  /// No nicknames, so everyone goes by the name the Quark sent.
  static const ChatNicknames none = ChatNicknames._none();

  final Map<int, String> _byId;
  final Map<String, String> _byUsername;

  /// Text that could be a mention of a whole username.
  static final RegExp _handle = RegExp(r'@([\w.-]*\w)');

  /// Account [userId]'s nickname, or null when it has none.
  String? of(int? userId) => _byId[userId];

  /// What [account] is called.
  String nameOf(ChatMemberUser account) =>
      account.alias ?? of(account.id) ?? account.username;

  /// The username to show beside [nameOf], or null when that already is it, or
  /// is an alias whose account the viewer may not see.
  String? accountNameOf(ChatMemberUser account) => account.alias != null
      ? account.accountName
      : of(account.id) == null
      ? null
      : account.username;

  /// What account [userId], whose username is [username], is called where it
  /// is picked from a list of accounts: both names, so either finds it.
  String pickerName(int userId, String username) => switch (of(userId)) {
    null => username,
    final nickname => '$nickname ($username)',
  };

  /// The nickname of each of [members] that has one, by the username a mention
  /// carries.
  Map<String, String> mentionLabels(List<ChatMember> members) => {
    for (final m in members)
      for (final u in m.accounts)
        if (u.alias == null) u.username: ?of(u.id),
  };

  /// [text] with each `@username` drawn as the nickname, for a line that shows
  /// a message without its formatting. Who is in the channel doesn't matter to
  /// it; a longer handle that starts with a username is left alone.
  String inText(String text) => ChatMentions.rename(
    text,
    _byUsername,
    others: [for (final m in _handle.allMatches(text)) m[1]!],
  );

  /// [text] with each `@nickname` as the username a message carries, to search
  /// messages for one.
  String toUsernames(String text) => ChatMentions.rename(text, {
    for (final MapEntry(:key, :value) in _byUsername.entries) value: key,
  });
}
