import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The scaffold of a viewer pushed over another page (the audio, video, PDF,
/// SVG and fallback viewers): the file [name] as the title, the page's
/// [actions]. The theme lives in Settings and, on a phone, the account
/// sheet (#4150).
///
/// With [onClose] the back button calls it; without, the app bar's own back
/// button pops the route the viewer was pushed on.
///
/// A false [showBar] leaves the bar out, so [body] fills the screen; the PDF
/// reader hides it while the reader reads (#4902).
class FileViewerChrome extends StatelessWidget {
  /// Creates the chrome around [body] for the file called [name].
  const FileViewerChrome({
    required this.name,
    required this.body,
    this.onClose,
    this.actions = const [],
    this.hasDownloadAction = false,
    this.showBar = true,
    super.key,
  });

  /// The file name shown as the title.
  final String name;

  /// Closes the viewer from its back button. Null leaves the app bar's own.
  final VoidCallback? onClose;

  /// The page's own bar buttons.
  final List<Widget> actions;

  /// Whether [actions] or [body] already provides a download control.
  final bool hasDownloadAction;

  /// Whether the bar shows.
  final bool showBar;

  /// The page's content.
  final Widget body;

  @override
  Widget build(BuildContext context) {
    if (EmbeddedFilePaneScope.maybeOf(context) != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showBar)
            EmbeddedFileViewerHeader(
              title: name,
              fileNameForIcon: name,
              actions: actions,
              hasDownloadAction: hasDownloadAction,
            ),
          Expanded(child: body),
        ],
      );
    }

    final onClose = this.onClose;
    return Scaffold(
      appBar: !showBar
          ? null
          : ChromeAppBar(
              leading: onClose == null ? null : BackButton(onPressed: onClose),
              title: Text(name),
              actions: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: QuarkTokens.of(context).spacingSm,
                  children: actions,
                ),
              ],
            ),
      body: body,
    );
  }
}
