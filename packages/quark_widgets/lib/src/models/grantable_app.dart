import 'package:flutter/widgets.dart';
import 'package:quark_icons/quark_icons.dart';

/// Every everyday app an admin can grant or revoke on a Quark account
/// (#4113, #4116, #4118), in canonical order.
enum GrantableApp {
  /// Files, Music, Trash, and file-backed Videos.
  files('files', 'Files', QuarkIcons.storage),

  /// Photos and photo-backed Videos.
  photos('photos', 'Photos', QuarkIcons.photo_library),

  /// The household calendar.
  calendar('calendar', 'Calendar', QuarkIcons.calendar_month_outlined),

  /// The document list and editor.
  docs('docs', 'Docs', QuarkIcons.description_outlined),

  /// The spreadsheet list and editor.
  sheets('sheets', 'Sheets', QuarkIcons.table_chart_outlined),

  /// The presentation list and editor.
  slides('slides', 'Slides', QuarkIcons.slideshow_outlined),

  /// The book library.
  books('books', 'Books', QuarkIcons.menu_book_outlined),

  /// Chat.
  chat('chat', 'Chat', QuarkIcons.forum_outlined),

  /// The encrypted vault.
  vault('vault', 'Vault', QuarkIcons.lock_outline);

  const GrantableApp(this.id, this.label, this.icon);

  /// The stable id the Quark API reads and writes, such as `files`.
  final String id;

  /// The human-readable name shown in pickers and account rows.
  final String label;

  /// The glyph shown beside [label] in pickers.
  final IconData icon;

  /// Every grantable app.
  static const Set<GrantableApp> all = {
    files,
    photos,
    calendar,
    docs,
    sheets,
    slides,
    books,
    chat,
    vault,
  };

  /// Every grantable app id in canonical order.
  static const List<String> allIds = [
    'files',
    'photos',
    'calendar',
    'docs',
    'sheets',
    'slides',
    'books',
    'chat',
    'vault',
  ];

  /// The app named [id], or null for an id this version does not know.
  static GrantableApp? byId(String id) {
    for (final app in values) {
      if (app.id == id) return app;
    }
    return null;
  }

  /// Parses [ids] into known [GrantableApp] values, ignoring unknown ids.
  static Set<GrantableApp> fromIds(Iterable<String> ids) =>
      Set<GrantableApp>.unmodifiable([for (final id in ids) ?byId(id)]);

  /// Returns the ids of [apps] in canonical [values] order.
  static List<String> toIds(Iterable<GrantableApp> apps) {
    final selected = apps.toSet();
    return List<String>.unmodifiable([
      for (final app in values)
        if (selected.contains(app)) app.id,
    ]);
  }

  /// Whether [apps] contains every grantable app.
  static bool isAll(Set<GrantableApp> apps) => apps.length == values.length;

  /// Returns the labels of [apps] in canonical [values] order.
  static List<String> orderedLabels(Set<GrantableApp> apps) =>
      List<String>.unmodifiable([
        for (final app in values)
          if (apps.contains(app)) app.label,
      ]);
}
