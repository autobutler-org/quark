import 'package:flutter/foundation.dart';

/// Something `ComputerBackupPanel` needs an answer to before it copies
/// anything (#5574), such as whether to start a first copy of 38 GB.
@immutable
class ComputerBackupQuestion {
  /// Creates a question.
  const ComputerBackupQuestion({
    required this.message,
    required this.acceptLabel,
    required this.declineLabel,
  });

  /// What is asked, in plain sentences.
  final String message;

  /// The label of the button that goes ahead.
  final String acceptLabel;

  /// The label of the button that does not.
  final String declineLabel;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComputerBackupQuestion &&
          other.message == message &&
          other.acceptLabel == acceptLabel &&
          other.declineLabel == declineLabel;

  @override
  int get hashCode => Object.hash(message, acceptLabel, declineLabel);
}
