import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The [VersionHistoryButton] in the slide editor's bar, on a window wide
/// enough for it (#4714).
///
/// Below [QuarkAppBarBottom.collapseBreakpoint] the bar has no room for
/// another button, and "Version history" is in the phone toolbar's labeled
/// "Format" menu instead (`slide_format_versions`), so this leaves nothing
/// there, as the Share button does.
///
/// Key prefixes: `version_history_button` on the button, as
/// [VersionHistoryButton].
class SlideVersionsBarButton extends StatelessWidget {
  /// The bar's version history action; [onPressed] opens the history, null
  /// shows it disabled.
  const SlideVersionsBarButton({required this.onPressed, super.key});

  /// Opens the version history; null while nothing is open.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) =>
      MediaQuery.sizeOf(context).width < QuarkAppBarBottom.collapseBreakpoint
      ? const SizedBox.shrink()
      : VersionHistoryButton(onPressed: onPressed);
}
