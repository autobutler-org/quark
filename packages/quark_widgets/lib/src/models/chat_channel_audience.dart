import 'chat_permission_preset.dart';

/// Who a new chat channel is for, as `QuarkChannelDialog` asks it (#2501).
///
/// It is a starting point, not a kind of channel: it decides what the
/// `everyone` group is given when the channel is made, and the channel's
/// members can be changed afterwards like any other's.
enum ChatChannelAudience {
  /// Only the people its owner adds.
  private(null),

  /// Every account reads and posts.
  everyone(ChatPermissionPreset.member),

  /// Every account reads and reacts, and only its owner, and whoever the
  /// owner lets, posts (#5638).
  noticeboard(ChatPermissionPreset.reactor);

  const ChatChannelAudience(this.everyonePreset);

  /// What the `everyone` group is given, or null when it is not added.
  final ChatPermissionPreset? everyonePreset;
}
