import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Where home is, for the trips view (#4187): trips are the photos taken far
/// from it. Says [message], and offers [onConfirm] under [confirmLabel] when
/// the caller has a suggestion to accept, and [onEdit] to set home by hand.
///
/// Key prefixes: `trip_home_card` on the card, `trip_home_confirm` and
/// `trip_home_edit` on its buttons.
///
/// ```dart
/// TripHomeCard(
///   message: 'Most of your photos were taken near Edinburgh. Is that home?',
///   confirmLabel: 'Yes, that is home',
///   onConfirm: controller.useSuggestedHome,
///   onEdit: editHome,
/// );
/// ```
class TripHomeCard extends StatelessWidget {
  /// Creates the card.
  const TripHomeCard({
    required this.message,
    required this.onEdit,
    this.confirmLabel,
    this.onConfirm,
    this.editLabel = 'Change home',
    this.isBusy = false,
    super.key,
  });

  /// What the card says about home.
  final String message;

  /// Opens setting home by hand.
  final VoidCallback onEdit;

  /// The label of the confirm button.
  final String? confirmLabel;

  /// Accepts the suggestion. Null, or a null [confirmLabel], leaves the
  /// button out.
  final VoidCallback? onConfirm;

  /// The label of the edit button.
  final String editLabel;

  /// Whether a save is running, which disables both buttons.
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final confirmLabel = this.confirmLabel;
    final onConfirm = this.onConfirm;
    return Container(
      key: const ValueKey('trip_home_card'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(QuarkIcons.home, size: 20, color: tokens.mutedForeground),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(color: tokens.foreground),
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.spacingSm),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            children: [
              if (confirmLabel != null && onConfirm != null)
                FilledButton(
                  key: const ValueKey('trip_home_confirm'),
                  onPressed: isBusy ? null : onConfirm,
                  child: Text(confirmLabel),
                ),
              OutlinedButton(
                key: const ValueKey('trip_home_edit'),
                onPressed: isBusy ? null : onEdit,
                child: Text(editLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
