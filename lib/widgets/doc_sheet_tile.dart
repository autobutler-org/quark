import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/list_date_label.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_icons/quark_icons.dart';

/// One doc, sheet or presentation in the Docs, Sheets and Slides lists, whether it matched by name
/// or by content, so the same file looks the same either way (#2272).
///
/// The file's own extension picks its icon, so a sheet on the Docs page still
/// looks like a sheet. The subtitle says where and when: `Documents ·
/// Yesterday` (#4227), so two files of one name tell apart.
class DocSheetTile extends StatelessWidget {
  /// Path relative to the device's files root, e.g. `reports/q1.qdoc`.
  final String relPath;

  /// Shown before the folder only when [showDevice] is set.
  final String deviceName;

  /// Whether the rows being shown span more than one device, so the device
  /// name tells same-named files apart instead of repeating on every row.
  final bool showDevice;

  /// When the file last changed, shown after the folder as a
  /// [listDateLabel]; null when the Quark did not say.
  final DateTime? modifiedAt;

  /// Matched text from a content search, shown under the location.
  final String? snippet;
  final VoidCallback onTap;

  /// Offered from the row's menu, keyed `doc_sheet_menu_<relPath>` and
  /// `doc_sheet_rename_<relPath>`. With no actions the row has no menu.
  final VoidCallback? onRename;

  /// Offered from the same menu, keyed `doc_sheet_share_<relPath>`; opens
  /// the share sheet (#1170).
  final VoidCallback? onShare;

  /// Offered from the same menu, keyed `doc_sheet_delete_<relPath>`. The
  /// caller confirms and moves the file to Trash (#3339).
  final VoidCallback? onDelete;

  const DocSheetTile({
    required this.relPath,
    required this.deviceName,
    required this.showDevice,
    required this.onTap,
    this.modifiedAt,
    this.snippet,
    this.onRename,
    this.onShare,
    this.onDelete,
    super.key,
  });

  /// Whether [relPath] names a spreadsheet rather than a document.
  static bool isSheet(String relPath) =>
      fileKindForName(relPath) == FileKind.qsheet;

  /// Whether [relPath] names a document.
  static bool isDoc(String relPath) =>
      fileKindForName(relPath) == FileKind.qdoc;

  /// Whether [relPath] names a presentation.
  static bool isSlides(String relPath) =>
      fileKindForName(relPath) == FileKind.qslide;

  /// Identifies a file across a filename listing and a content search, which
  /// spell the same path with and without a leading slash.
  static String fileKey(String deviceSerial, String relPath) =>
      '$deviceSerial:${relPath.replaceAll(RegExp(r'^/+'), '')}';

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final sheet = isSheet(relPath);
    final slides = isSlides(relPath);
    final accent = sheet
        ? Colors.green.shade600
        : slides
        ? colorScheme.tertiary
        : colorScheme.primary;

    final slash = relPath.lastIndexOf('/');
    final filename = relPath.substring(slash + 1);
    final folder = slash < 0 ? '' : relPath.substring(0, slash);
    final modifiedAt = this.modifiedAt;
    final location = [
      if (showDevice && deviceName.isNotEmpty) deviceName,
      if (folder.isNotEmpty) folder,
      if (modifiedAt != null) listDateLabel(modifiedAt),
    ].join(' · ');
    final snippet = this.snippet;
    final subtitleStyle = TextStyle(
      fontSize: 12,
      color: colorScheme.onSurface.withValues(alpha: 0.55),
    );

    final onRename = this.onRename;
    final onShare = this.onShare;
    final onDelete = this.onDelete;
    final entries = [
      if (onRename != null)
        QuarkMenuEntry(
          key: ValueKey('doc_sheet_rename_$relPath'),
          label: 'Rename',
          onSelected: onRename,
        ),
      if (onShare != null)
        QuarkMenuEntry(
          key: ValueKey('doc_sheet_share_$relPath'),
          label: 'Share',
          onSelected: onShare,
        ),
      if (onDelete != null)
        QuarkMenuEntry(
          key: ValueKey('doc_sheet_delete_$relPath'),
          label: 'Delete',
          destructive: true,
          onSelected: onDelete,
        ),
    ];
    void openMenu(Offset position) =>
        showQuarkMenu(context, position: position, entries: entries);
    // A right-click (#2276) or a long press (#5731) on the row opens the same
    // menu as its button.
    return GestureDetector(
      onLongPressStart: entries.isEmpty
          ? null
          : (details) => openMenu(details.globalPosition),
      onSecondaryTapUp: entries.isEmpty
          ? null
          : (details) => openMenu(details.globalPosition),
      child: ListTile(
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(
            sheet
                ? QuarkIcons.table_chart_outlined
                : slides
                ? QuarkIcons.slideshow_outlined
                : QuarkIcons.description_outlined,
            size: 18,
            color: accent,
          ),
        ),
        title: Text(
          filename.replaceAll(
            RegExp(r'\.(qdoc|qsheet|qslide)$', caseSensitive: false),
            '',
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: location.isEmpty && snippet == null
            ? null
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (location.isNotEmpty)
                    Text(
                      location,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: subtitleStyle,
                    ),
                  if (snippet != null)
                    Text(
                      snippet,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: subtitleStyle,
                    ),
                ],
              ),
        trailing: entries.isEmpty
            ? null
            : QuarkMenuButton(
                key: ValueKey('doc_sheet_menu_$relPath'),
                entries: entries,
              ),
        onTap: onTap,
      ),
    );
  }
}
