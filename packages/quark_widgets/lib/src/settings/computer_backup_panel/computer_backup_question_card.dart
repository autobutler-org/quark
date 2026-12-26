import 'package:material_ui/material_ui.dart';

import '../../models/computer_backup_question.dart';
import '../../theme/quark_tokens.dart';

/// The question a `ComputerBackupPanel` asks before it copies anything, with
/// a button for each answer.
///
/// Key prefixes: `computer_backup_question` on the card,
/// `computer_backup_accept` and `computer_backup_decline` on the buttons.
///
/// ```dart
/// ComputerBackupQuestionCard(question: question, onAnswer: answer);
/// ```
class ComputerBackupQuestionCard extends StatelessWidget {
  /// Creates the card asking [question].
  const ComputerBackupQuestionCard({
    required this.question,
    this.onAnswer,
    super.key,
  });

  /// What is asked.
  final ComputerBackupQuestion question;

  /// Called with true to go ahead and false not to. Null disables both
  /// buttons.
  final ValueChanged<bool>? onAnswer;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onAnswer = this.onAnswer;

    return Card(
      key: const ValueKey('computer_backup_question'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacingMd,
          children: [
            // Read out when it appears: the backup waits for the answer.
            Semantics(liveRegion: true, child: Text(question.message)),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                FilledButton(
                  key: const ValueKey('computer_backup_accept'),
                  onPressed: onAnswer == null ? null : () => onAnswer(true),
                  child: Text(question.acceptLabel),
                ),
                OutlinedButton(
                  key: const ValueKey('computer_backup_decline'),
                  onPressed: onAnswer == null ? null : () => onAnswer(false),
                  child: Text(question.declineLabel),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
