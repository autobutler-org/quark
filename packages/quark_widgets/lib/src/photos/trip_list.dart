import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/trip_item.dart';
import '../theme/quark_tokens.dart';
import 'trip_list/trip_row.dart';

/// The trips found in a person's photos, newest first (#4187): each with its
/// cover photo, its name or place, and its dates and photo count.
///
/// Holds nothing: the trips come in as [trips], the cover of each from
/// [coverBuilder], and a tap goes out through [onOpen]. [header] scrolls with
/// the list, above the trips, so a note about home can sit there. While
/// [isLoading] and with no trips a loader shows; [error] replaces the list;
/// with no trips [emptyMessage] says why.
///
/// Key prefixes: `trip_<id>` on each trip, `trip_list_empty` on the empty
/// message and `trip_list_error` on the error.
///
/// ```dart
/// TripList(
///   header: TripHomeCard(message: 'Home is Edinburgh', onEdit: editHome),
///   trips: controller.trips,
///   coverBuilder: (context, trip) => Image.network(coverUrl(trip.id)),
///   onOpen: (id) => context.push('/photos/trips/$id'),
///   emptyMessage: 'No trips yet.',
/// );
/// ```
class TripList extends StatelessWidget {
  /// Creates the list over [trips].
  const TripList({
    required this.trips,
    required this.coverBuilder,
    required this.onOpen,
    required this.emptyMessage,
    this.header,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The trips, newest first.
  final List<TripItem> trips;

  /// Builds a trip's cover. The caller supplies the image.
  final Widget Function(BuildContext context, TripItem trip) coverBuilder;

  /// Called with the id of a trip that was tapped.
  final ValueChanged<String> onOpen;

  /// What shows when there are no trips.
  final String emptyMessage;

  /// Shown above the trips, scrolling with them.
  final Widget? header;

  /// Whether the trips are loading. Shows a loader while there are none.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final header = this.header;
    final error = this.error;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        ?header,
        if (header != null) SizedBox(height: tokens.spacingMd),
        if (error != null)
          Text(
            error,
            key: const ValueKey('trip_list_error'),
            textAlign: TextAlign.center,
          )
        else if (isLoading && trips.isEmpty)
          const Center(child: QuarkLoader())
        else if (trips.isEmpty)
          Text(
            emptyMessage,
            key: const ValueKey('trip_list_empty'),
            style: TextStyle(color: tokens.mutedForeground),
          )
        else
          for (final trip in trips)
            TripRow(
              item: trip,
              cover: coverBuilder(context, trip),
              onOpen: () => onOpen(trip.id),
            ),
      ],
    );
  }
}
