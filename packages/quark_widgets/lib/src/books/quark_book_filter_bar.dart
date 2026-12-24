import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/show_quark_menu.dart';
import '../models/book_filter.dart';
import '../models/quark_menu_entry.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_filter_bar/book_filter_chip.dart';

/// The filter chips over a library of books: **All**, **Unread**,
/// **Reading** and **Finished**, one picked at a time, then **More filters**,
/// whose menu picks the kind of book and, when [drives] holds more than one,
/// the drive. The chips wrap onto a second line rather than run off a narrow
/// screen, and each answers taps across 48dp.
///
/// **More filters** is tinted, and counts what is on, while its kind or drive
/// is anything but all; the menu ticks the current choices. The bar draws no
/// motion of its own.
///
/// Key prefixes: `book_filter_<status>` on each chip (`book_filter_all`,
/// `book_filter_unread`, `book_filter_reading`, `book_filter_finished`),
/// `book_filter_saved` when [onSavedOnly] is set, `book_filter_more` on
/// **More filters**, and in its menu `book_filter_kind_<kind>` (`all`, `epub`,
/// `pdf`, `cbz`, `audiobook`), `book_filter_drive_all` and
/// `book_filter_drive_<id>` for each of [drives].
///
/// ```dart
/// QuarkBookFilterBar(
///   status: filters.status,
///   kind: filters.kind,
///   drives: const [
///     BookDrive(id: 'internal', name: 'Built-in storage'),
///     BookDrive(id: 'SN1', name: 'Photos drive'),
///   ],
///   drive: filters.drive,
///   onStatus: controller.setStatus,
///   onKind: controller.setKind,
///   onDrive: controller.setDrive,
/// );
/// ```
class QuarkBookFilterBar extends StatelessWidget {
  /// Shows the chips with [status], [kind] and [drive] picked.
  const QuarkBookFilterBar({
    required this.status,
    required this.kind,
    required this.onStatus,
    required this.onKind,
    this.drives = const [],
    this.drive,
    this.onDrive,
    this.savedOnly,
    this.onSavedOnly,
    this.savedLabel = 'Saved',
    super.key,
  });

  /// The picked chip.
  final BookStatusFilter status;

  /// The kind of book picked in **More filters**.
  final BookKindFilter kind;

  /// Called with the chip tapped.
  final ValueChanged<BookStatusFilter> onStatus;

  /// Called with the kind picked in **More filters**.
  final ValueChanged<BookKindFilter> onKind;

  /// The drives the books are on. With fewer than two, the menu offers no
  /// drive.
  final List<BookDrive> drives;

  /// The [BookDrive.id] of the picked drive; null for every drive.
  final String? drive;

  /// Called with the id of the drive picked in **More filters**, or null for
  /// **All drives**.
  final ValueChanged<String?>? onDrive;

  /// Whether the library is narrowed to books saved on this device; null hides
  /// the chip (for example on web).
  final bool? savedOnly;

  /// Called when the **Saved** chip is toggled; null hides the chip.
  final ValueChanged<bool>? onSavedOnly;

  /// Label for the offline filter chip; defaults to `'Saved'`.
  final String savedLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final showDrives = drives.length > 1 && onDrive != null;
    final on =
        (kind == BookKindFilter.all ? 0 : 1) +
        (showDrives && drive != null ? 1 : 0);
    List<QuarkMenuEntry> entries() => [
      for (final k in BookKindFilter.values)
        QuarkMenuEntry(
          key: ValueKey('book_filter_kind_${k.name}'),
          label: k.label,
          icon: k == kind ? QuarkIcons.check : null,
          onSelected: () => onKind(k),
        ),
      if (showDrives) ...[
        const QuarkMenuEntry.divider(),
        QuarkMenuEntry(
          key: const ValueKey('book_filter_drive_all'),
          label: 'All drives',
          icon: drive == null ? QuarkIcons.check : null,
          onSelected: () => onDrive!(null),
        ),
        for (final d in drives)
          QuarkMenuEntry(
            key: ValueKey('book_filter_drive_${d.id}'),
            label: d.name,
            icon: d.id == drive ? QuarkIcons.check : null,
            onSelected: () => onDrive!(d.id),
          ),
      ],
    ];
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingXs,
      ),
      child: Wrap(
        spacing: tokens.spacingSm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final s in BookStatusFilter.values)
            BookFilterChip(
              key: ValueKey('book_filter_${s.name}'),
              label: s.label,
              selected: s == status,
              onPressed: () => onStatus(s),
            ),
          if (savedOnly != null && onSavedOnly != null)
            BookFilterChip(
              key: const ValueKey('book_filter_saved'),
              label: savedLabel,
              selected: savedOnly!,
              onPressed: () => onSavedOnly!(!savedOnly!),
            ),
          // The menu drops from the chip, so it needs the chip's context.
          Builder(
            builder: (chipContext) => BookFilterChip(
              key: const ValueKey('book_filter_more'),
              label: on == 0 ? 'More filters' : 'More filters ($on)',
              icon: QuarkIcons.tune,
              selected: on > 0,
              onPressed: () => showQuarkMenu(
                chipContext,
                position: quarkMenuAnchor(chipContext),
                entries: entries(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
