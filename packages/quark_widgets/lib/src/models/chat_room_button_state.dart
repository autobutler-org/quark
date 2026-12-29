/// What `QuarkRoomButton` offers for a channel's voice room (#5938).
enum ChatRoomButtonState {
  /// The person is outside the room and can join.
  join,

  /// Joining is under way.
  joining,

  /// The person is in the room and can leave.
  leave,

  /// The room holds as many people as the Quark carries.
  full,

  /// Nobody has shared the channel's key with this person yet, so they
  /// could not hear anyone.
  waitingForKey,

  /// The room can't be used, for a reason the app supplies.
  unavailable,
}
