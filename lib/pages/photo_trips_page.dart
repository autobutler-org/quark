import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/trips_controller.dart';
import 'package:quark/models/trip.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/trip_text.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The signed-in account's trips (#4187): its photos taken far from home,
/// grouped by when they were taken, newest first, each with a cover, its
/// name or place, and its dates and count. A drill-down from Photos at
/// `/photos/trips`, so it has a back button rather than the drawer.
///
/// Above the trips, a card says where home is. Until the account sets one
/// it offers where most photos were taken to confirm, or a home set by hand.
/// An account whose photo map is off has no trips, and the page says how to
/// turn them on. Tapping a trip opens its photos.
class PhotoTripsPage extends StatefulWidget {
  /// Creates the page.
  const PhotoTripsPage({super.key, this.controller});

  /// Overrides the controller, for a test. Null uses the real services.
  final TripsController? controller;

  @override
  State<PhotoTripsPage> createState() => _PhotoTripsPageState();
}

class _PhotoTripsPageState extends State<PhotoTripsPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final TripsController _controller =
      widget.controller ?? TripsController();

  @override
  Future<void> refresh() => _controller.load();

  /// Asks for home by hand, starting from the current or suggested one.
  Future<void> _editHome() async {
    final overview = _controller.overview;
    final start = overview?.home ?? overview?.suggestedHome;
    final home = await showDialog<TripHome>(
      context: context,
      builder: (dialogContext) => TripHomeDialog(
        initialLat: start?.lat,
        initialLon: start?.lon,
        initialRadiusKm: start?.radiusKm ?? 50,
        onSave: (lat, lon, radiusKm) => Navigator.of(
          dialogContext,
        ).pop(TripHome(lat: lat, lon: lon, radiusKm: radiusKm)),
        onCancel: () => Navigator.of(dialogContext).pop(),
      ),
    );
    if (home != null) await _controller.setHome(home);
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final overview = c.overview;
        final error = c.error;
        final enabled = overview?.enabled ?? true;
        final hasHome = overview?.home != null;
        return Scaffold(
          key: const ValueKey('photo_trips_page'),
          appBar: ChromeAppBar(
            title: const Text('Trips'),
            actions: [
              if (c.hiddenCount > 0)
                QuarkBarIconButton(
                  key: const ValueKey('photo_trips_show_hidden'),
                  icon: c.showHidden
                      ? QuarkIcons.visibility_off
                      : QuarkIcons.visibility,
                  tooltip: c.showHidden
                      ? 'Leave out hidden trips'
                      : 'Show hidden trips',
                  onPressed: c.toggleShowHidden,
                ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: manualRefresh,
            child: TripList(
              header: overview == null || !enabled
                  ? null
                  : TripHomeCard(
                      message: TripText.home(overview),
                      confirmLabel: hasHome || overview.suggestedHome == null
                          ? null
                          : 'Yes, that is home',
                      onConfirm: c.useSuggestedHome,
                      editLabel: hasHome ? 'Change home' : 'Choose home',
                      onEdit: _editHome,
                      isBusy: c.isSaving,
                    ),
              trips: c.items,
              isLoading: isInitialLoad || c.isLoading,
              error: error == null
                  ? null
                  : Errors.message(error, 'load your trips'),
              emptyMessage: !enabled
                  ? 'Trips use where your photos were taken. Turn on the '
                        'photo map in Settings to see them.'
                  : hasHome
                  ? 'No trips yet. A trip is at least 10 photos over a '
                        'day or more, taken far from home.'
                  : 'Once home is set, your trips show here.',
              coverBuilder: (context, trip) {
                final cover = c.coverSource(trip.id);
                return PhotoThumbnail(
                  url: c.coverUrl(trip.id),
                  path: cover?.path,
                  serial: cover?.serial,
                );
              },
              onOpen: (id) => context.go(AppRoutes.photoTrip(id)),
            ),
          ),
        );
      },
    );
  }
}
