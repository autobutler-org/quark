import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A strip under the app bar that says something about remote access on this
/// device: an [icon], a [message], and an [action] when there is something to
/// do about it. The action moves below the message when they do not fit side
/// by side.
class RemoteAccessNotice extends StatelessWidget {
  /// Creates the strip.
  const RemoteAccessNotice({
    required this.icon,
    required this.message,
    this.action,
    super.key,
  });

  /// The glyph before the message.
  final IconData icon;

  /// What to say.
  final String message;

  /// The button after it, or null.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Material(
      color: tokens.warning.withValues(alpha: 0.15),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: action == null ? tokens.spacingSm : 0,
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: tokens.warning),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [Text(message), ?action],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
