import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/theater_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/videos/videos_show_body.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One show of the Videos theater (#4709), at `/videos/show?path=<folder>`:
/// its seasons in order, Specials last, and each season's episodes in order,
/// marked watched or part way for the signed-in user. An episode opens in
/// the video player, which resumes where it stopped.
///
/// Key prefixes: `videos_back` on the bar's way back to TV, and the
/// [VideosShowBody] prefixes.
class VideosShowPage extends StatefulWidget {
  /// Creates the page for the show whose folder is [relPath] on [serial].
  /// [controller] is for tests.
  const VideosShowPage({
    required this.relPath,
    this.serial = '',
    this.controller,
    super.key,
  });

  /// The show's folder, files-relative.
  final String relPath;

  /// The drive the show is on; empty for the internal one.
  final String serial;

  /// The page's state; the real service when null.
  final TheaterController? controller;

  @override
  State<VideosShowPage> createState() => _VideosShowPageState();
}

class _VideosShowPageState extends State<VideosShowPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final TheaterController _controller =
      widget.controller ?? TheaterController();

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  void _play(String relPath, String serial) => openFilePage(
    GoRouter.of(context),
    AppRoutes.viewFilePath(
      relPath,
      serial: serial.isEmpty ? null : serial,
      from: AppRoutes.videosShow(widget.relPath, serial: widget.serial),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final show = _controller.showAt(widget.relPath, serial: widget.serial);
        return QuarkPageScaffold(
          title: show?.title ?? 'Show',
          icon: QuarkIcons.movie_outlined,
          onRefresh: manualRefresh,
          isRefreshing: isRefreshing,
          actions: [
            QuarkBarIconButton(
              key: const ValueKey('videos_back'),
              icon: QuarkIcons.arrow_back,
              tooltip: 'Back to TV',
              onPressed: () => context.go(AppRoutes.videosTab(VideosTab.tv)),
            ),
          ],
          drawer: const AppDrawer(activeSection: QuarkDrawerSection.videos),
          body: RefreshIndicator(
            onRefresh: manualRefresh,
            child: VideosShowBody(
              controller: _controller,
              show: show,
              loading: isInitialLoad && _controller.theater == null,
              onOpenVideo: _play,
            ),
          ),
        );
      },
    );
  }
}
