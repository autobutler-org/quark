import 'package:flutter/foundation.dart';

/// One microphone to choose in a voice room, as `QuarkMicrophoneList` needs it
/// (#5986).
@immutable
class ChatMicrophoneItem {
  /// Creates the microphone [id], called [name].
  const ChatMicrophoneItem({required this.id, required this.name});

  /// What the system knows it by, unique in the list.
  final String id;

  /// What the system calls it.
  final String name;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMicrophoneItem && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}
