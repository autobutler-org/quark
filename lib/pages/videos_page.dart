import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/theater_controller.dart';
import 'package:quark/models/theater.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/videos/videos_body.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Videos page (#4709): a theater over the folders named Movies and TV,
/// in two tabs with their own URLs. Films are one poster per title; a show
/// opens its seasons and episodes. Every tile says whether the signed-in user
/// watched it, and the Continue watching row sits above both.
///
/// Folders are found by name alone, and titles, seasons and episodes come
/// from file and folder names: nothing is looked up online.
class VideosPage extends StatefulWidget {
  /// Creates the page on [tab]. [controller] is for tests, which pass one
  /// with a fake service.
  const VideosPage({
    this.tab = VideosTab.movies,
    this.onTabSelected,
    this.controller,
    super.key,
  });

  /// The tab to show.
  final VideosTab tab;

  /// Called with the tab the user picked. Null keeps the choice in the view.
  final ValueChanged<VideosTab>? onTabSelected;

  /// The page's state; the real service when null.
  final TheaterController? controller;

  @override
  State<VideosPage> createState() => _VideosPageState();
}

class _VideosPageState extends State<VideosPage>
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
      from: AppRoutes.videosTab(widget.tab),
    ),
  );

  void _openShow(TheaterShow show) =>
      context.go(AppRoutes.videosShow(show.relPath, serial: show.deviceSerial));

  @override
  Widget build(BuildContext context) {
    return QuarkPageScaffold(
      title: 'Videos',
      icon: QuarkIcons.movie_outlined,
      onRefresh: manualRefresh,
      isRefreshing: isRefreshing,
      drawer: const AppDrawer(activeSection: QuarkDrawerSection.videos),
      // A phone's bar has no refresh button, so the grids pull to refresh
      // (#4150). They sit in a tab view, one scrollable deeper than the
      // indicator listens by default.
      body: RefreshIndicator(
        onRefresh: manualRefresh,
        notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => VideosBody(
            controller: _controller,
            loading: isInitialLoad && _controller.theater == null,
            tab: widget.tab,
            onTabSelected: (tab) => widget.onTabSelected?.call(tab),
            onOpenVideo: _play,
            onOpenShow: _openShow,
          ),
        ),
      ),
    );
  }
}
