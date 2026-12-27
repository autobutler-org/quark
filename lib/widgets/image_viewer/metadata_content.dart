import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/photo_dates.dart';
import 'package:quark/utils/photo_location.dart';
import 'package:quark/widgets/image_viewer/info_row.dart';
import 'package:quark/widgets/image_viewer/section.dart';
import 'package:quark/widgets/photo_locations/photo_map_preview.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:url_launcher/url_launcher.dart';

/// The metadata sections shown in the photo viewer, shared by the desktop
/// sidebar and the mobile drawer.
///
/// A photo with a GPS position shows the place the Quark named for it
/// ("Paris, France", #4334), or its coordinates when no place lies near, and
/// an "Open in Maps" row (`photo_info_open_in_maps`) under either, which
/// hands the position to a maps site only when tapped. While the photo map is
/// on (#4277), a small map preview (`photo_map_preview`) sits above them and
/// opens the Locations view centered there (#3557).
///
/// A location set or removed by hand on the Quark (#4175) says so under the
/// place, or reads "Location removed". [onEditLocation], when given, adds an
/// "Edit location" row (`photo_info_edit_location`), or "Add location" for a
/// photo with none, and shows the section even then.
///
/// [caption], when given, is the photo's Caption section (#4176), first:
/// it says what the photo is. [tags], when given, is the photo's Tags section
/// (#3567), last.
///
/// The date shown is the one the Quark sorts by (#4174), on the clock where
/// the photo was taken when its time zone is known ("14:02 · UTC+1"). A
/// corrected date says what the camera said beneath it. [onEditDate], when
/// given, adds an "Edit date and time" row (`photo_info_edit_date`).
///
/// File Info always shows. Without [PhotoMetadata] it falls back to [name]
/// and, when the caller knows it, the file's size, so a photo with no
/// metadata never opens on an empty sheet (#4235).
class MetadataContent {
  /// The sections for the photo named [name]. [fileSize] is its size in
  /// bytes when the caller knows it, used only while [metadata] is null.
  static List<Widget> sections({
    required BuildContext context,
    required String name,
    int? fileSize,
    required PhotoMetadata? metadata,
    required bool loading,
    required void Function(AlbumRef) onAlbumTap,
    Widget? caption,
    Widget? tags,
    VoidCallback? onEditLocation,
    VoidCallback? onEditDate,
  }) {
    if (loading) {
      return const [
        Center(
          child: Padding(padding: EdgeInsets.all(32), child: QuarkLoader()),
        ),
      ];
    }

    final sections = <Widget>[?caption];

    final exif = metadata?.exif;
    final taken = metadata?.date;
    final current = taken?.current;
    final mtime = metadata?.mtime;
    final displayDate = current != null
        ? PhotoDates.wallClock(current.takenAt, current.offsetMinutes)
        : (exif?.dateTaken ?? mtime)?.toLocal();
    final zone = current?.offsetMinutes;
    final original = taken?.original;
    final originalDate = original == null
        ? null
        : PhotoDates.wallClock(original.takenAt, original.offsetMinutes);
    if (displayDate != null) {
      sections.add(
        Section(
          title: 'Date & Time',
          children: [
            InfoRow(
              icon: QuarkIcons.calendar_today_outlined,
              value:
                  '${CalendarLabels.dayTitle(displayDate)}, ${displayDate.year}',
            ),
            InfoRow(
              icon: QuarkIcons.access_time_outlined,
              value: zone == null
                  ? CalendarLabels.time(displayDate)
                  : '${CalendarLabels.time(displayDate)} · '
                        '${PhotoDates.offsetLabel(zone)}',
            ),
            if (taken?.edited ?? false)
              Padding(
                key: const ValueKey('photo_info_camera_date'),
                padding: const EdgeInsets.only(left: 40, top: 2),
                child: Text(
                  originalDate == null
                      ? 'The camera recorded no date'
                      : DateUtils.isSameDay(originalDate, displayDate)
                      ? 'Camera said ${CalendarLabels.time(originalDate)}'
                      : 'Camera said ${CalendarLabels.dayTitle(originalDate)}, '
                            '${originalDate.year}, '
                            '${CalendarLabels.time(originalDate)}',
                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                ),
              )
            else if (current == null && exif?.dateTaken == null)
              const Padding(
                padding: EdgeInsets.only(left: 40, top: 2),
                child: Text(
                  'Estimated from file date',
                  style: TextStyle(color: Colors.white70, fontSize: 11),
                ),
              ),
            if (onEditDate != null)
              InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: const ValueKey('photo_info_edit_date'),
                onTap: onEditDate,
                child: const InfoRow(
                  icon: QuarkIcons.edit_outlined,
                  value: 'Edit date and time',
                  tappable: true,
                ),
              ),
          ],
        ),
      );
    }

    final settings = AppSettings.instance;
    final hasLocation = exif?.hasLocation == true;
    final overridden = metadata?.locationOverridden ?? false;
    if (hasLocation || overridden || onEditLocation != null) {
      sections.add(
        Section(
          title: 'Location',
          children: [
            if (hasLocation) ...[
              // Follows the photo map setting and the photos grant live
              // (#4277, #4119): off, the preview is gone and no tile is
              // fetched.
              ListenableBuilder(
                listenable: Listenable.merge([
                  settings.photoMapEnabled,
                  settings.photoMapTiles,
                  settings.photoMapCustomTileUrl,
                  settings.apps,
                ]),
                builder: (context, _) =>
                    !settings.photoMapEnabled.value ||
                        !settings.hasApp(AppId.photos)
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: PhotoMapPreview(
                          latitude: exif!.latitude!,
                          longitude: exif.longitude!,
                          tiles: settings.photoMapTiles.value,
                          customTileUrl: settings.photoMapCustomTileUrl.value,
                          onOpen: () => context.push(
                            AppRoutes.photoLocations,
                            extra: LatLng(exif.latitude!, exif.longitude!),
                          ),
                        ),
                      ),
              ),
              InfoRow(
                icon: QuarkIcons.location_on_outlined,
                value:
                    exif!.place ??
                    '${exif.latitude!.toStringAsFixed(5)}, '
                        '${exif.longitude!.toStringAsFixed(5)}',
              ),
              if (overridden)
                const Padding(
                  padding: EdgeInsets.only(left: 40, top: 2),
                  child: Text(
                    'Set by hand',
                    style: TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                ),
              InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: const ValueKey('photo_info_open_in_maps'),
                onTap: () => launchUrl(
                  photoMapUri(exif.latitude!, exif.longitude!),
                  mode: LaunchMode.externalApplication,
                ),
                child: const InfoRow(
                  icon: QuarkIcons.open_in_new,
                  value: 'Open in Maps',
                  tappable: true,
                ),
              ),
            ] else
              InfoRow(
                icon: QuarkIcons.location_on_outlined,
                value: overridden ? 'Location removed' : 'No location',
              ),
            if (onEditLocation != null)
              InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: const ValueKey('photo_info_edit_location'),
                onTap: onEditLocation,
                child: InfoRow(
                  icon: QuarkIcons.edit_outlined,
                  value: hasLocation ? 'Edit location' : 'Add location',
                  tappable: true,
                ),
              ),
          ],
        ),
      );
    }

    if (exif?.hasCameraInfo == true) {
      final rows = <Widget>[];
      final cam = exif!;
      final makeModel = [
        cam.make,
        cam.model,
      ].where((s) => s != null && s.isNotEmpty).join(' ');
      if (makeModel.isNotEmpty) {
        rows.add(
          InfoRow(icon: QuarkIcons.camera_alt_outlined, value: makeModel),
        );
      }
      if (cam.lens != null && cam.lens!.isNotEmpty) {
        rows.add(InfoRow(icon: QuarkIcons.lens_outlined, value: cam.lens!));
      }
      final settings = <String>[];
      if (cam.aperture != null) settings.add('f/${cam.aperture}');
      if (cam.shutterSpeed != null) settings.add(cam.shutterSpeed!);
      if (cam.iso != null) settings.add('ISO ${cam.iso}');
      if (settings.isNotEmpty) {
        rows.add(InfoRow(icon: QuarkIcons.tune, value: settings.join('  ·  ')));
      }
      if (cam.focalLength != null) {
        rows.add(
          InfoRow(
            icon: QuarkIcons.straighten_outlined,
            value: '${cam.focalLength} mm',
          ),
        );
      }
      if (rows.isNotEmpty) {
        sections.add(Section(title: 'Camera', children: rows));
      }
    }

    // Without metadata (a local asset, or a failed fetch) the section still
    // says what the viewer knows, rather than leaving the sheet empty (#4235).
    final fileName = metadata?.fileName ?? name;
    final size = metadata?.fileSize ?? fileSize;
    final ext = fileName.contains('.')
        ? fileName.split('.').last.toUpperCase()
        : 'FILE';
    sections.add(
      Section(
        title: 'File Info',
        children: [
          InfoRow(icon: QuarkIcons.insert_drive_file_outlined, value: fileName),
          InfoRow(icon: QuarkIcons.image_outlined, value: ext),
          if (size != null)
            InfoRow(
              icon: QuarkIcons.storage,
              value: StorageDevice.formatBytes(size),
            ),
          if (metadata != null && metadata.width > 0 && metadata.height > 0)
            InfoRow(
              icon: QuarkIcons.photo_size_select_large_outlined,
              value: '${metadata.width} × ${metadata.height}',
            ),
        ],
      ),
    );

    if (metadata != null && metadata.albums.isNotEmpty) {
      sections.add(
        ListenableBuilder(
          listenable: settings.apps,
          builder: (context, _) => settings.hasApp(AppId.photos)
              ? Section(
                  title: 'Albums',
                  children: metadata.albums
                      .map(
                        (a) => InkWell(
                          mouseCursor: WidgetStateMouseCursor.clickable,
                          onTap: () => onAlbumTap(a),
                          child: InfoRow(
                            icon: QuarkIcons.photo_album_outlined,
                            value: a.name,
                            tappable: true,
                          ),
                        ),
                      )
                      .toList(),
                )
              : const SizedBox.shrink(),
        ),
      );
    }

    if (tags != null) sections.add(tags);

    return sections;
  }
}
