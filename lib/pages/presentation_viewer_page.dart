import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/presentation_viewer_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/document_properties_sheet.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark/widgets/presentation_viewer/presentation_imported_dialog.dart';
import 'package:quark/widgets/presentation_viewer/presentation_viewer_body.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The read-only presentation viewer at `/presentation/<path>` (#3268, #3274):
/// a `.pptx`, `.pptm`, `.ppsx`, or `.odp` file drawn one slide at a time on
/// `SlideCanvas.readOnly`, with previous/next navigation, a slide counter, a
/// thumbnail strip on wide windows, toggleable speaker notes, and a
/// dismissible notice when parts of the original file could not be shown.
///
/// "Present" hands the loaded deck to the full-window presenter starting on
/// the current slide. "Open as Quark slides" (shown when the account holds
/// [AppId.slides], #4119) imports the file into a sibling `.qslide` and offers
/// to open it in the editor; the original is never changed. Download saves the
/// original file.
///
/// Keys: `presentation_viewer_present`, `presentation_viewer_open_as_slides`,
/// `presentation_viewer_properties`, and `presentation_viewer_download`.
class PresentationViewerPage extends StatefulWidget {
  /// The file's files-relative path.
  final String filePath;

  /// The device the file is on, empty for the internal drive.
  final String deviceSerial;

  /// The slide to open at, counting from 0 (e.g. when returning from Present).
  final int startIndex;

  /// The viewer's state; a test passes one with fake reads.
  final PresentationViewerController? controller;

  /// Creates the read-only presentation viewer page.
  const PresentationViewerPage({
    required this.filePath,
    this.deviceSerial = '',
    this.startIndex = 0,
    this.controller,
    super.key,
  });

  @override
  State<PresentationViewerPage> createState() => _PresentationViewerPageState();
}

class _PresentationViewerPageState extends State<PresentationViewerPage> {
  late final PresentationViewerController _controller =
      widget.controller ??
      PresentationViewerController(
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
        startIndex: widget.startIndex,
      );

  String get _name => widget.filePath.split('/').last;

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _present() {
    final presentation = _controller.presentation;
    if (presentation == null || !_controller.canPresent) return;
    replaceFilePage(
      GoRouter.of(context),
      AppRoutes.slidePresent(
        widget.filePath,
        serial: widget.deviceSerial,
        slide: _controller.index + 1,
      ),
      extra: presentation,
    );
  }

  void _openSlides(String path) {
    final embedded = EmbeddedFilePaneScope.maybeOfUnwatched(context);
    if (embedded?.onSelectFilePath != null) {
      embedded!.onSelectFilePath!(path, widget.deviceSerial);
      return;
    }
    openFilePage(
      GoRouter.of(context),
      AppRoutes.slideFile(
        path,
        serial: widget.deviceSerial,
        from: GoRouter.maybeOf(context) != null
            ? GoRouterState.of(context).uri.toString()
            : null,
      ),
    );
  }

  Future<void> _importAsSlides() async {
    try {
      final result = await _controller.importAsSlides();
      if (!mounted) return;
      final open =
          result.warnings.isEmpty ||
          await showDialog<bool>(
                context: context,
                builder: (_) => PresentationImportedDialog(result: result),
              ) ==
              true;
      if (open && mounted) _openSlides(result.path);
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.importPowerPoint(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_controller, AppSettings.instance.apps]),
      builder: (context, _) => FileRouteChrome(
        filePath: widget.filePath,
        deviceSerial: widget.deviceSerial,
        hasDownloadAction: true,
        actions: [
          QuarkBarChip(
            key: const ValueKey('presentation_viewer_present'),
            icon: QuarkIcons.play_arrow,
            label: 'Present',
            tooltip: 'Present from this slide',
            onPressed: _controller.canPresent ? _present : null,
          ),
          if (AppSettings.instance.hasApp(AppId.slides))
            QuarkBarChip(
              key: const ValueKey('presentation_viewer_open_as_slides'),
              icon: QuarkIcons.slideshow,
              label: 'Open as Quark slides',
              tooltip: 'Open as Quark slides',
              onPressed: _controller.canImport ? _importAsSlides : null,
            ),
          QuarkBarIconButton(
            key: const ValueKey('presentation_viewer_properties'),
            icon: QuarkIcons.info_outline,
            tooltip: 'Properties',
            onPressed: () =>
                showControllerPropertiesSheet(context, _controller),
          ),
          QuarkBarIconButton(
            key: const ValueKey('presentation_viewer_download'),
            icon: QuarkIcons.download_outlined,
            tooltip: 'Download',
            onPressed: () => downloadViewedFile(
              context,
              path: widget.filePath,
              serial: serialOrNull(widget.deviceSerial),
              name: _name,
            ),
          ),
        ],
        body: SafeArea(
          top: false,
          child: PresentationViewerBody(controller: _controller),
        ),
      ),
    );
  }
}
