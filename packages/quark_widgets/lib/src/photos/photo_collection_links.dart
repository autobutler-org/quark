import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// The two ways out of the library to the photos a person took out of it
/// (#4487): Archive, and Private, which sits behind their password. Built to
/// sit in a [PhotoLibrarySidebar]'s `collections` slot, so it is on screen
/// wherever the library's categories and albums are: the wide sidebar and a
/// phone's library sheet.
///
/// [onLocations], when given, adds a way out to Locations, the library on a
/// map (#3557). With [onTrips], a Trips link comes first: the photos grouped
/// by the trips they were taken on (#4187).
///
/// Opening a collection is the caller's: [onTrips], [onArchive], [onPrivate]
/// and [onLocations] go out, and the caller navigates.
///
/// Key prefixes: `photo_collection_link_trips`,
/// `photo_collection_link_archive`, `photo_collection_link_private` and
/// `photo_collection_link_locations`.
///
/// ```dart
/// PhotoCollectionLinks(
///   onArchive: () => context.go('/photos/archive'),
///   onPrivate: () => context.go('/photos/private'),
///   onLocations: () => context.go('/photos/locations'),
/// );
/// ```
class PhotoCollectionLinks extends StatelessWidget {
  /// Creates the links.
  const PhotoCollectionLinks({
    required this.onArchive,
    required this.onPrivate,
    this.onLocations,
    this.onTrips,
    super.key,
  });

  /// Opens the trips. Null leaves the link out, for an account that keeps
  /// where its photos were taken to itself.
  final VoidCallback? onTrips;

  /// Opens the archive.
  final VoidCallback onArchive;

  /// Opens the private collection.
  final VoidCallback onPrivate;

  /// Opens the Locations view. Null leaves its link out, as when the photo
  /// map is turned off.
  final VoidCallback? onLocations;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleMedium;
    final onTrips = this.onTrips;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (onTrips != null)
          ListTile(
            key: const ValueKey('photo_collection_link_trips'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(QuarkIcons.location_on_outlined),
            title: Text('Trips', style: style),
            onTap: onTrips,
          ),
        ListTile(
          key: const ValueKey('photo_collection_link_archive'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(QuarkIcons.archive_outlined),
          title: Text('Archive', style: style),
          onTap: onArchive,
        ),
        ListTile(
          key: const ValueKey('photo_collection_link_private'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(QuarkIcons.lock_outline),
          title: Text('Private', style: style),
          onTap: onPrivate,
        ),
        if (onLocations != null)
          ListTile(
            key: const ValueKey('photo_collection_link_locations'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(QuarkIcons.map),
            title: Text('Locations', style: style),
            onTap: onLocations,
          ),
      ],
    );
  }
}
