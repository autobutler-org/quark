// cspell:ignore duckduckgo

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/book_lookup_normalize.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Whether the system text-share sheet is offered for selected book text
/// (#4866): iOS and Android only, never web or desktop.
bool get canShareBookSelection =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);

/// Builds the external browser URL for a "Search the web" action on [query].
Uri bookWebSearchUri(String query) =>
    Uri.https('duckduckgo.com', '/', {'q': query.trim()});

/// What [shareSelectedBookText] opens the system share sheet with. Tests swap
/// this because headless tests have no platform share sheet.
@visibleForTesting
Future<ShareResult> Function(ShareParams params) shareBookText =
    SharePlus.instance.share;

/// What [searchBookTextOnWeb] opens the external browser with. Tests swap this
/// so they never launch a real browser.
@visibleForTesting
Future<bool> Function(Uri uri) openBookWebSearch = (uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

/// Copies [text] to the clipboard with brief confirmation feedback.
Future<void> copySelectedBookText(BuildContext context, String text) =>
    copyToClipboard(context, text);

/// Hands [text] to the device's share sheet on iOS and Android, anchored on an
/// iPad at [context]'s bounds when available.
Future<void> shareSelectedBookText(BuildContext context, String text) async {
  Rect? origin;
  final box = context.findRenderObject();
  if (box is RenderBox && box.hasSize && box.size != Size.zero) {
    origin = box.localToGlobal(Offset.zero) & box.size;
  }
  try {
    await shareBookText(ShareParams(text: text, sharePositionOrigin: origin));
  } catch (e) {
    if (context.mounted) {
      showMessage(context, Errors.message(e, 'share the selected text'));
    }
  }
}

/// Opens the browser with [text] as a web search query. Called only when the
/// reader taps "Search the web".
Future<void> searchBookTextOnWeb(BuildContext context, String text) async {
  final query = text.trim();
  if (query.isEmpty) return;
  try {
    final launched = await openBookWebSearch(bookWebSearchUri(query));
    if (!launched && context.mounted) {
      showMessage(
        context,
        Errors.message(Exception('launchUrl returned false'), 'search the web'),
      );
    }
  } catch (e) {
    if (context.mounted) {
      showMessage(context, Errors.message(e, 'search the web'));
    }
  }
}

/// Builds the [QuarkBookSelectionMenu] action list for [selection] on the
/// current platform (#4866, #4870, #4876, #4879).
///
/// Offers Highlight and Note when handlers are supplied, Look up for 1-to-4-word
/// selections (<= 60 characters) when [onLookUp] is provided, plus Copy, Search
/// in book (when [onSearchInBook] is provided), and Search the web everywhere,
/// and Share on iOS and Android. Each action clears the active selection via
/// [onAfterAction] before running.
List<BookSelectionAction> buildBookSelectionActions(
  BuildContext context, {
  required BookSelection selection,
  required VoidCallback onAfterAction,
  ValueChanged<String>? onLookUp,
  ValueChanged<String>? onSearchInBook,
  ValueChanged<BookSelection>? onHighlight,
  ValueChanged<BookSelection>? onNote,
  ValueChanged<BookSelection>? onReadFromHere,
}) => [
  if (onReadFromHere != null)
    BookSelectionAction(
      id: 'read_from_here',
      label: 'Read from here',
      icon: QuarkIcons.reader_read_aloud,
      onPressed: () {
        onAfterAction();
        onReadFromHere(selection);
      },
    ),
  if (onHighlight != null)
    BookSelectionAction(
      id: 'highlight',
      label: 'Highlight',
      icon: QuarkIcons.reader_highlight,
      onPressed: () {
        onAfterAction();
        onHighlight(selection);
      },
    ),
  if (onNote != null)
    BookSelectionAction(
      id: 'note',
      label: 'Note',
      icon: QuarkIcons.reader_note,
      onPressed: () {
        onAfterAction();
        onNote(selection);
      },
    ),
  if (onLookUp != null && canLookUpBookSelection(selection.text))
    BookSelectionAction(
      id: 'look_up',
      label: 'Look up',
      icon: QuarkIcons.menu_book_outlined,
      onPressed: () {
        final text = selection.text;
        onAfterAction();
        onLookUp(text);
      },
    ),
  BookSelectionAction(
    id: 'copy',
    label: 'Copy',
    icon: QuarkIcons.content_copy,
    onPressed: () {
      final text = selection.text;
      onAfterAction();
      copySelectedBookText(context, text);
    },
  ),
  if (onSearchInBook != null)
    BookSelectionAction(
      id: 'search_in_book',
      label: 'Search in book',
      icon: QuarkIcons.search,
      onPressed: () {
        final text = selection.text;
        onAfterAction();
        onSearchInBook(text);
      },
    ),
  BookSelectionAction(
    id: 'search_web',
    label: 'Search the web',
    icon: QuarkIcons.search,
    onPressed: () {
      final text = selection.text;
      onAfterAction();
      searchBookTextOnWeb(context, text);
    },
  ),
  if (canShareBookSelection)
    BookSelectionAction(
      id: 'share',
      label: 'Share',
      icon: QuarkIcons.share_outlined,
      onPressed: () {
        final text = selection.text;
        onAfterAction();
        shareSelectedBookText(context, text);
      },
    ),
];
