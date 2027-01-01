import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark/widgets/layout/leave_pop_scope.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
import 'package:quark_widgets/quark_widgets.dart' show QuarkDisplayFeatures;

/// The scaffold of a viewer or editor opened at its own file URL (the code,
/// Markdown, plaintext and 3D model pages): the file name as the title, a
/// back button and the page's [actions]. The theme lives in Settings and,
/// on a phone, the account sheet (#4150).
///
/// Back is [leaveFilePage], and a system back does the same through
/// [LeavePopScope], so a page with nothing underneath never closes the app
/// (#2078).
///
/// The bar ends with Share ([ShareFileButton]), unless [showsShare] is false
/// for a page that has it in a menu.
///
/// A false [showBar] leaves the bar out, so [body] fills the screen; the book
/// reader hides it while the reader reads (#4842).
///
/// A non-null [backStep] takes a system back in the page's place: the book
/// reader's return from a jump (#4846). The page sets it to null once there
/// is nothing to step back from, and back leaves as usual.
class FileRouteChrome extends StatelessWidget {
  /// Creates the chrome around [body] for the file at [filePath].
  const FileRouteChrome({
    required this.filePath,
    required this.body,
    this.deviceSerial = '',
    this.dirty = false,
    this.actions = const [],
    this.hasDownloadAction = false,
    this.showsShare = true,
    this.beforeSharing,
    this.title,
    this.showBar = true,
    this.backStep,
    super.key,
  });

  /// The title in the bar; null shows the file's name.
  final String? title;

  /// Whether the bar shows.
  final bool showBar;

  /// Called on a system back instead of leaving; null leaves.
  final VoidCallback? backStep;

  /// The file's files-relative path; its last segment is the title.
  final String filePath;

  /// The device the file is on, empty for the internal drive.
  final String deviceSerial;

  /// Marks the title with a dot for unsaved changes.
  final bool dirty;

  /// The page's own bar buttons.
  final List<Widget> actions;

  /// Whether [actions] or [body] already provides a download control.
  final bool hasDownloadAction;

  /// Whether the bar ends with Share.
  final bool showsShare;

  /// Stores unsaved edits before Share sends the file; false stops it.
  final Future<bool> Function()? beforeSharing;

  /// The page's content.
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final name = filePath.split('/').last;
    final shown = title ?? name;
    final actions = [
      ...this.actions,
      if (showsShare)
        ShareFileButton(
          path: filePath,
          deviceSerial: deviceSerial,
          beforeSharing: beforeSharing,
        ),
    ];
    if (EmbeddedFilePaneScope.maybeOf(context) != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showBar)
            EmbeddedFileViewerHeader(
              title: dirty ? '$shown •' : shown,
              fileNameForIcon: name,
              actions: actions,
              hasDownloadAction: hasDownloadAction,
            ),
          Expanded(child: body),
        ],
      );
    }

    void leave() => leaveFilePage(context, filePath, serial: deviceSerial);

    final split = QuarkDisplayFeatures.of(
      context,
    ).splitFor(direction: Directionality.of(context), minSeamWidth: 0);
    final actionRow = Row(mainAxisSize: MainAxisSize.min, children: actions);
    final scaffold = Scaffold(
      appBar: showBar
          ? ChromeAppBar(
              title: Text(dirty ? '$shown •' : shown),
              leading: BackButton(onPressed: leave),
              actions: [
                // Bar controls carry their own margin inside their 48dp touch
                // target (#2605), so extra spacing here would overflow a 360dp
                // phone bar once a viewer adds several actions.
                if (split == null)
                  actionRow
                else
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: split.contentSubScreen.width,
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: actionRow,
                    ),
                  ),
              ],
            )
          : null,
      body: body,
    );
    return LeavePopScope(onLeave: leave, backStep: backStep, child: scaffold);
  }
}
