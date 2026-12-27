import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/image_viewer/viewer_backdrop.dart';
import 'package:quark/widgets/image_viewer/viewer_chrome.dart';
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
///
/// With a [pull], the bar and the page behind [body] fade as a swipe down
/// takes the content away, as the photo viewer's do (#5729).
class FileViewerChrome extends StatelessWidget {
  /// Creates the chrome around [body] for the file called [name].
  const FileViewerChrome({
    required this.name,
    required this.body,
    this.onClose,
    this.actions = const [],
    this.hasDownloadAction = false,
    this.showBar = true,
    this.pull,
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

  /// How far a swipe down has pulled the content in [body]; null when it
  /// cannot be pulled. Split view keeps its header either way.
  final ValueListenable<PhotoPull>? pull;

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
    final pull = this.pull;
    final bar = ChromeAppBar(
      leading: onClose == null ? null : BackButton(onPressed: onClose),
      title: Text(name),
      actions: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: QuarkTokens.of(context).spacingSm,
          children: actions,
        ),
      ],
    );
    final scaffold = Scaffold(
      backgroundColor: pull == null ? null : Colors.transparent,
      appBar: !showBar
          ? null
          : pull == null
          ? bar
          : ViewerChrome(hidden: false, pull: pull, child: bar),
      body: body,
    );
    if (pull == null) return scaffold;
    return Stack(
      fit: StackFit.expand,
      children: [
        ViewerBackdrop(
          pull: pull,
          color: Theme.of(context).scaffoldBackgroundColor,
        ),
        scaffold,
      ],
    );
  }
}
