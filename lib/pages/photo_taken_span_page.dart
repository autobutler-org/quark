import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/photo_grid_config.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/photos/open_taken_span_photo.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Every photo taken between [from] and [to] that the signed-in account can
/// see, oldest first (#4830): where a calendar event's See all lands, at
/// `/photos/taken`. It is a drill-down, so it has a back button rather than
/// the drawer. A tap opens a photo in the viewer or a video in the player.
class PhotoTakenSpanPage extends StatefulWidget {
  /// Creates the page for the span [from] to [to], titled [title].
  const PhotoTakenSpanPage({
    required this.from,
    required this.to,
    this.title = '',
    this.controller,
    super.key,
  });

  /// When the span starts, inclusive.
  final DateTime from;

  /// When the span ends, exclusive.
  final DateTime to;

  /// What the span is called, the event's title; empty titles it "Photos".
  final String title;

  /// Overrides the controller, for a test. Null uses the real services.
  final TakenSpanController? controller;

  @override
  State<PhotoTakenSpanPage> createState() => _PhotoTakenSpanPageState();
}

class _PhotoTakenSpanPageState extends State<PhotoTakenSpanPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final TakenSpanController _controller =
      widget.controller ??
      TakenSpanController(from: widget.from, to: widget.to);
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  Future<void> refresh() => _controller.load();

  /// Fetches the next page as the grid nears its end.
  void _onScroll() {
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent * 0.8) {
      _controller.loadMore();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final columns = PhotoGridConfig.columnsFor(
      QuarkSplitView.contentWidthOf(context, isSidebarCollapsed: true),
      PhotoGridConfig.defaultColumns,
    );
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final error = c.error;
        return Scaffold(
          key: const ValueKey('photo_taken_span_page'),
          appBar: ChromeAppBar(
            title: Text(widget.title.isEmpty ? 'Photos' : widget.title),
          ),
          body: RefreshIndicator(
            onRefresh: manualRefresh,
            child: CustomScrollView(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                PhotoGrid(
                  photos: c.photos,
                  crossAxisCount: columns,
                  selectedIds: const {},
                  selectionMode: false,
                  isLoading: isInitialLoad || c.isLoading,
                  error: error == null
                      ? null
                      : Errors.message(error, 'load the photos'),
                  hasMore: c.hasMore,
                  isLoadingMore: c.isLoadingMore,
                  emptyState: const EmptyStateWidget(
                    icon: QuarkIcons.photo_library,
                    headline: 'No photos from this time',
                    subtext:
                        'Photos taken then show here once Quark has read '
                        'their dates.',
                  ),
                  thumbnailBuilder: (context, photo) => PhotoThumbnail(
                    url: c.thumbnailUrl(photo.id),
                    path: c.thumbnailSource(photo.id)?.path,
                    serial: c.thumbnailSource(photo.id)?.serial,
                  ),
                  onTap: (index) => openTakenSpanPhoto(context, c, index),
                  onLongPress: (index) => openTakenSpanPhoto(context, c, index),
                  longPressOpensMenu: false,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
