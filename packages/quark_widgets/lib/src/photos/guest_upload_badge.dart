import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// Compact badge on a photo uploaded through an album guest upload link
/// (#4183), showing plain "Added by a guest" attribution (plus the guest's
/// optional name when provided).
///
/// Colors are fixed rather than themed, matching `SharedLibraryBadge` and
/// `LiveBadge`, because the pill sits over a photograph rather than a surface.
///
/// Emits no `ValueKey`s; the tile or row hosting it carries its own key.
///
/// ```dart
/// if (photo.addedByGuest)
///   GuestUploadBadge(guestName: photo.guestName),
/// ```
class GuestUploadBadge extends StatelessWidget {
  /// Creates the badge.
  const GuestUploadBadge({this.guestName, super.key});

  /// Optional display name typed by the guest when uploading.
  final String? guestName;

  /// Plain attribution string for tooltips, semantics, and detail headers.
  static String label([String? guestName]) {
    final trimmed = guestName?.trim() ?? '';
    return trimmed.isEmpty ? 'Added by a guest' : 'Added by a guest ($trimmed)';
  }

  @override
  Widget build(BuildContext context) {
    final text = label(guestName);
    return Tooltip(
      message: text,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(3),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              QuarkIcons.person_outline,
              size: 12,
              color: Colors.white,
            ),
            const SizedBox(width: 2),
            Text(
              'Guest',
              semanticsLabel: text,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w600,
                height: 1.1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
