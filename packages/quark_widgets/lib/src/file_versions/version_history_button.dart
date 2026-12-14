import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';

/// An editor bar's action that opens the open file's version history
/// (#4714): a history glyph explained by its tooltip, which a screen reader
/// announces too. The page decides what opening it means; the slide editor
/// saves first and shows the same sheet Files does.
///
/// Key prefixes: `version_history_button` on the button.
///
/// ```dart
/// VersionHistoryButton(onPressed: openVersionHistory);
/// ```
class VersionHistoryButton extends StatelessWidget {
  /// Creates the button; a null [onPressed] shows it disabled.
  const VersionHistoryButton({
    required this.onPressed,
    super.key = const ValueKey('version_history_button'),
  });

  /// What the tooltip, a screen reader and a menu row call the action.
  static const label = 'Version history';

  /// Opens the version history; null while there is no file to show it for.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => QuarkBarIconButton(
    icon: QuarkIcons.history,
    tooltip: label,
    onPressed: onPressed,
  );
}
