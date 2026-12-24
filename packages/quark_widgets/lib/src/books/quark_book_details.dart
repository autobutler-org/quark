// cspell:ignore Atuan

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/format_bytes.dart';
import '../core/quark_detail_row.dart';
import '../core/quark_loader.dart';
import '../models/book_details_item.dart';
import '../models/book_offline_state.dart';
import '../theme/quark_tokens.dart';
import 'book_offline_badge.dart';
import 'quark_book_details/book_details_actions.dart';
import 'quark_book_details/book_details_description.dart';
import 'quark_book_details/book_details_header.dart';
import 'quark_book_details/book_details_section.dart';

/// About this book (#4896): one book's cover, title, authors and series,
/// its description, where and when it was published, the file it is and
/// where it is kept, and the reader's own history with it, with the actions
/// a reader takes from there.
///
/// It is the body of a sheet; the caller puts it in one, such as
/// `showQuarkSheet`. Values in, callbacks out: it fetches nothing, and a
/// field [book] does not have is left out rather than shown empty, as is a
/// section left with no fields. An action whose callback is null is left
/// out too, so **Add to collection…** and tapping an author or the series
/// appear only once the caller offers them.
///
/// The description is plain text and is never read as markup. One past
/// [longDescriptionChars], or of more than two paragraphs, shows its first
/// [previewLines] lines and **More**; [descriptionExpanded] says which, and
/// [onToggleDescription] asks to switch.
///
/// While [loading], a small loader stands where the description goes;
/// [error] is shown there instead when the extra details could not be had.
/// Nothing animates, so reduced motion needs nothing here.
///
/// Key prefixes: `book_details_read`, `book_details_mark_finished`,
/// `book_details_mark_unread`, `book_details_add_to_collection`,
/// `book_details_edit` and
/// `book_details_download` on the actions; `book_details_author_<index>` and
/// `book_details_series` on the authors and the series; `book_details_more`
/// on More or Less; `book_details_show_in_files` on that button;
/// `book_details_loading` and `book_details_error`; and
/// `book_details_<field>` on each field's row, where field is `publisher`,
/// `published`, `language`, `pages`, `file`, `where`, `progress`, `started`
/// or `finished_on`.
///
/// ```dart
/// QuarkBookDetails(
///   book: const BookDetailsItem(id: 'tombs.epub', title: 'The Tombs of Atuan'),
///   onRead: () => open(book),
///   onDownload: () => download(book),
/// );
/// ```
class QuarkBookDetails extends StatelessWidget {
  /// Shows what is known about [book].
  const QuarkBookDetails({
    required this.book,
    required this.onRead,
    this.coverBuilder,
    this.loading = false,
    this.error,
    this.descriptionExpanded = false,
    this.onToggleDescription,
    this.onMarkFinished,
    this.onMarkUnread,
    this.onAddToCollection,
    this.onDownload,
    this.onSaveOffline,
    this.onCancelOffline,
    this.onRemoveOffline,
    this.saveOfflineLabel = 'Save on this phone',
    this.removeOfflineLabel = 'Remove from this phone',
    this.savedOfflineLabel = 'Saved on this phone',
    this.onEdit,
    this.onShowInFiles,
    this.onAuthor,
    this.onSeries,
    super.key,
  });

  /// A description longer than this many characters is cut to
  /// [previewLines] until **More** is tapped.
  static const int longDescriptionChars = 320;

  /// How many lines of a long description show before **More**.
  static const int previewLines = 6;

  /// The book to describe.
  final BookDetailsItem book;

  /// Builds the cover image; null draws the placeholder.
  final WidgetBuilder? coverBuilder;

  /// Whether the details past what [book] already holds are on their way.
  final bool loading;

  /// Why those details could not be had, in words; null when they could.
  final String? error;

  /// Whether a long description shows whole.
  final bool descriptionExpanded;

  /// Called by **More** and **Less**.
  final VoidCallback? onToggleDescription;

  /// Called by **Read**, or **Continue** for a started book.
  final VoidCallback onRead;

  /// Called by **Mark as finished**, offered for a book not finished.
  final VoidCallback? onMarkFinished;

  /// Called by **Mark as unread**, offered for a book started or finished.
  final VoidCallback? onMarkUnread;

  /// Called by **Add to collection…**.
  final VoidCallback? onAddToCollection;

  /// Called by **Download**.
  final VoidCallback? onDownload;

  /// Called by **Save on this phone** when the book is not yet saved locally.
  final VoidCallback? onSaveOffline;

  /// Called by **Cancel download** while saving locally.
  final VoidCallback? onCancelOffline;

  /// Called by **Remove from this phone** when saved locally.
  final VoidCallback? onRemoveOffline;

  /// Button label for [onSaveOffline].
  final String saveOfflineLabel;

  /// Button label for [onRemoveOffline].
  final String removeOfflineLabel;

  /// Badge label shown when saved locally.
  final String savedOfflineLabel;

  /// Called by **Edit details**, offered to someone who can change the
  /// book.
  final VoidCallback? onEdit;

  /// Called by **Show in Files**, beside where the book is kept.
  final VoidCallback? onShowInFiles;

  /// Called with an author's name when it is tapped; null leaves the
  /// authors as plain text.
  final ValueChanged<String>? onAuthor;

  /// Called when the series is tapped; null leaves it as plain text.
  final VoidCallback? onSeries;

  /// Whether [description] is long enough to fold.
  static bool isLong(String description) =>
      description.length > longDescriptionChars ||
      '\n\n'.allMatches(description).length >= 2;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final localizations = MaterialLocalizations.of(context);
    final b = book;
    String date(DateTime d) {
      final local = d.toLocal();
      return '${localizations.formatShortMonthDay(local)}, ${local.year}';
    }

    final kind = b.isPdf
        ? 'PDF document'
        : b.isAudiobook
        ? 'Audiobook'
        : 'EPUB book';
    final where = b.folder.isEmpty
        ? b.drive
        : [if (b.drive.isNotEmpty) b.drive, b.folder].join(' · ');
    final verb = b.isAudiobook ? 'listened' : 'read';
    final progress = b.finished
        ? 'Finished'
        : b.progress > 0
        ? '${(b.progress * 100).floor().clamp(1, 99)}% $verb'
        : b.started
        ? 'Started'
        : 'Not started yet';
    final error = this.error;
    final showInFiles = onShowInFiles;

    QuarkDetailRow row(String field, String label, String value) =>
        QuarkDetailRow(
          key: ValueKey('book_details_$field'),
          label: label,
          value: value,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        BookDetailsHeader(
          book: b,
          coverBuilder: coverBuilder,
          onAuthor: onAuthor,
          onSeries: onSeries,
        ),
        if (b.offlineState != null &&
            b.offlineState!.status != BookOfflineStatus.notSaved) ...[
          SizedBox(height: tokens.spacingSm),
          Align(
            alignment: Alignment.centerLeft,
            child: BookOfflineBadge(
              state: b.offlineState!,
              savedLabel: savedOfflineLabel,
              showSize: true,
              keyPrefix: 'book_details_offline',
            ),
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        BookDetailsActions(
          book: b,
          onRead: onRead,
          onMarkFinished: onMarkFinished,
          onMarkUnread: onMarkUnread,
          onAddToCollection: onAddToCollection,
          onDownload: onDownload,
          onSaveOffline: onSaveOffline,
          onCancelOffline: onCancelOffline,
          onRemoveOffline: onRemoveOffline,
          saveOfflineLabel: saveOfflineLabel,
          removeOfflineLabel: removeOfflineLabel,
          onEdit: onEdit,
        ),
        if (loading)
          Padding(
            key: const ValueKey('book_details_loading'),
            padding: EdgeInsets.only(top: tokens.spacingMd),
            child: const Center(child: QuarkLoader(size: 20)),
          ),
        if (error != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingMd),
            child: Text(
              error,
              key: const ValueKey('book_details_error'),
              style: TextStyle(color: tokens.secondaryForeground),
            ),
          ),
        if (b.description.isNotEmpty)
          BookDetailsDescription(
            description: b.description,
            foldable: isLong(b.description),
            expanded: descriptionExpanded,
            previewLines: previewLines,
            onToggle: onToggleDescription,
          ),
        BookDetailsSection(
          title: 'Publication',
          children: [
            if (b.publisher.isNotEmpty)
              row('publisher', 'Publisher', b.publisher),
            if (b.published.isNotEmpty)
              row('published', 'Published', b.published),
            if (b.language.isNotEmpty) row('language', 'Language', b.language),
            if (b.pageCount > 0) row('pages', 'Pages', '${b.pageCount}'),
          ],
        ),
        BookDetailsSection(
          title: 'File',
          children: [
            row(
              'file',
              'Kind',
              b.size > 0 ? '$kind · ${formatBytes(b.size)}' : kind,
            ),
            if (where.isNotEmpty)
              QuarkDetailRow(
                key: const ValueKey('book_details_where'),
                label: 'Kept in',
                value: where,
                actions: [
                  if (showInFiles != null)
                    TextButton.icon(
                      key: const ValueKey('book_details_show_in_files'),
                      onPressed: showInFiles,
                      icon: const Icon(QuarkIcons.folder_open),
                      label: const Text('Show in Files'),
                    ),
                ],
              ),
          ],
        ),
        BookDetailsSection(
          title: b.isAudiobook ? 'Your listening' : 'Your reading',
          children: [
            row('progress', 'Progress', progress),
            if (b.startedAt case final started?)
              row('started', 'Started on', date(started)),
            if (b.finishedAt case final finished?)
              row('finished_on', 'Finished on', date(finished)),
          ],
        ),
      ],
    );
  }
}
