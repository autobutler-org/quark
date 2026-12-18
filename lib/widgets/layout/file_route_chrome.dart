import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/router.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/embedded_file_viewer_header.dart';
import 'package:quark/widgets/layout/leave_pop_scope.dart';

/// The scaffold of a viewer or editor opened at its own file URL (the code,
/// Markdown, plaintext and 3D model pages): the file name as the title, a
/// back button and the page's [actions]. The theme lives in Settings and,
/// on a phone, the account sheet (#4150).
///
/// Back pops when there is a page underneath and otherwise leaves the file
/// route through `AppRoutes.leaveFile`; a system back does the same through
/// [LeavePopScope], so a page opened by `context.go` never closes the app
/// (#2078).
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

  /// The page's content.
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final name = filePath.split('/').last;
    final shown = title ?? name;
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

    final canPop = context.canPop();
    void leave() => context.go(
      AppRoutes.leaveFile(context, filePath, serial: deviceSerial),
    );

    final scaffold = Scaffold(
      appBar: showBar
          ? ChromeAppBar(
              title: Text(dirty ? '$shown •' : shown),
              leading: BackButton(onPressed: canPop ? context.pop : leave),
              actions: [
                // Bar controls carry their own margin inside their 48dp touch
                // target (#2605), so extra spacing here would overflow a 360dp
                // phone bar once a viewer adds several actions.
                Row(mainAxisSize: MainAxisSize.min, children: actions),
              ],
            )
          : null,
      body: body,
    );
    return LeavePopScope(onLeave: leave, backStep: backStep, child: scaffold);
  }
}
