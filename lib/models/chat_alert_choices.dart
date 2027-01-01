import 'package:quark/models/chat_channel.dart';

/// Which new messages in a channel alert the account's phones (#5629).
enum ChatAlertLevel {
  /// Every new message, which is the default.
  all('All messages'),

  /// Only a message that mentions the account. Closed-app alerts cannot check
  /// for mentions because messages are end-to-end encrypted (#6038).
  mentions(
    'Mentions only',
    note:
        'No alerts while Quark is closed, because messages are end-to-end '
        'encrypted.',
  ),

  /// None, mentions included.
  muted('Muted');

  const ChatAlertLevel(this.label, {this.note});

  /// What the channel's menu calls it.
  final String label;

  /// What else the channel's menu says under [label], when a choice has a
  /// limit to explain.
  final String? note;
}

/// Why a new message alerts, which decides what the alert says.
enum ChatAlertReason {
  /// The channel alerts for every message.
  message,

  /// The message mentions the account, in a channel at
  /// [ChatAlertLevel.mentions].
  mention,
}

/// The account's choices about chat alerts, as its settings hold them
/// (#2427, #5629), and [reasonToAlert], the one rule that turns them into an
/// alert or none, for the open app and the background check alike.
///
/// Each level but the default is a list of channel ids. An app from before
/// #5629 reads only the muted one, so a channel in both lists is muted.
/// Whatever is in neither, or can't be read as a list of ids, is at
/// [ChatAlertLevel.all].
class ChatAlertChoices {
  /// Builds the choices explicitly.
  const ChatAlertChoices({
    this.doNotDisturb = false,
    this.muted = const {},
    this.mentionsOnly = const {},
    this.hideNames = false,
  });

  /// Reads them out of the account's [settings].
  ChatAlertChoices.fromSettings(Map<String, dynamic> settings)
    : doNotDisturb = settings[doNotDisturbKey] == true,
      muted = _idsIn(settings[mutedKey]),
      mentionsOnly = _idsIn(settings[mentionsOnlyKey]),
      hideNames = settings[hideNamesKey] == true;

  /// The key in the account's settings of [doNotDisturb].
  static const String doNotDisturbKey = 'chatDoNotDisturb';

  /// The key in the account's settings of [muted].
  static const String mutedKey = 'mutedChatChannels';

  /// The key in the account's settings of [mentionsOnly].
  static const String mentionsOnlyKey = 'mentionsOnlyChatChannels';

  /// The key in the account's settings of [hideNames].
  static const String hideNamesKey = 'chatAlertsHideNames';

  /// Whether the account stopped every chat alert, whatever the level.
  final bool doNotDisturb;

  /// The ids of the channels at [ChatAlertLevel.muted].
  final Set<int> muted;

  /// The ids of the channels at [ChatAlertLevel.mentions], unless also in
  /// [muted].
  final Set<int> mentionsOnly;

  /// Whether alerts leave out the names of channels and people (#5846).
  final bool hideNames;

  /// The level of channel [channelId].
  ChatAlertLevel levelOf(int channelId) => muted.contains(channelId)
      ? ChatAlertLevel.muted
      : mentionsOnly.contains(channelId)
      ? ChatAlertLevel.mentions
      : ChatAlertLevel.all;

  /// Why a new message in [channel] alerts, or null when it doesn't.
  ///
  /// [mentionsMe] says whether the message mentions the account. It is asked
  /// only at [ChatAlertLevel.mentions], so at any other level no message is
  /// opened, and it answers false for one this device can't open. A direct
  /// message has no such level and counts as [ChatAlertLevel.all].
  Future<ChatAlertReason?> reasonToAlert(
    ChatChannel channel, {
    required Future<bool> Function() mentionsMe,
  }) async {
    if (doNotDisturb) return null;
    return switch (levelOf(channel.id)) {
      ChatAlertLevel.muted => null,
      ChatAlertLevel.mentions when !channel.isDirect =>
        await mentionsMe() ? ChatAlertReason.mention : null,
      _ => ChatAlertReason.message,
    };
  }

  /// [settings] with channel [channelId] at [level] and every other setting
  /// as it was. Ids not in [channels], the ones the account is still in, are
  /// dropped, so the lists stay short.
  static Map<String, dynamic> withLevel(
    Map<String, dynamic> settings,
    int channelId,
    ChatAlertLevel level, {
    required Set<int> channels,
  }) {
    final next = {...settings};
    for (final (key, itsLevel) in [
      (mutedKey, ChatAlertLevel.muted),
      (mentionsOnlyKey, ChatAlertLevel.mentions),
    ]) {
      final ids = _idsIn(settings[key]).intersection(channels)
        ..remove(channelId);
      if (level == itsLevel) ids.add(channelId);
      // Left out when empty, which is how the Quark spells the default.
      ids.isEmpty ? next.remove(key) : next[key] = ids.toList();
    }
    return next;
  }

  static Set<int> _idsIn(Object? ids) => ids is List
      ? {for (final id in ids.whereType<num>()) id.toInt()}
      : <int>{};
}
