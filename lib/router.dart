// cspell:ignore gcode toolpath
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/connect_link.dart';
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/invite_link.dart';
import 'package:quark/models/trash_item.dart';
import 'package:quark/pages/account_and_data_page.dart';
import 'package:quark/pages/api_explorer_page.dart';
import 'package:quark/pages/audiobook_player_page.dart';
import 'package:quark/pages/book_collection_page.dart';
import 'package:quark/pages/book_group_page.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/pages/comic_reader_page.dart';
import 'package:quark/pages/books_page.dart';
import 'package:quark/pages/calendar_page.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/pages/cloud_import_page.dart';
import 'package:quark/pages/code_viewer_page.dart';
import 'package:quark/pages/connect_page.dart';
import 'package:quark/pages/connect_phone_page.dart';
import 'package:quark/pages/display_speaker_page.dart';
import 'package:quark/pages/display_sign_in_page.dart';
import 'package:quark/pages/docs_page.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/pages/document_viewer_page.dart';
import 'package:quark/pages/feeds_page.dart';
import 'package:quark/pages/file_browser_page.dart';
import 'package:quark/pages/file_viewer_page.dart';
import 'package:quark/pages/google_drive_import_page.dart';
import 'package:quark/pages/invite_page.dart';
import 'package:quark/pages/login_page.dart';
import 'package:quark/pages/markdown_viewer_page.dart';
import 'package:quark/pages/gcode_viewer_page.dart';
import 'package:quark/pages/model_viewer_page.dart';
import 'package:quark/pages/classical_composer_page.dart';
import 'package:quark/pages/classical_work_page.dart';
import 'package:quark/pages/music_album_page.dart';
import 'package:quark/pages/music_artist_page.dart';
import 'package:quark/pages/music_page.dart';
import 'package:quark/pages/music_playlist_page.dart';
import 'package:quark/pages/smart_playlist_page.dart';
import 'package:quark/pages/pair_quark_page.dart';
import 'package:quark/pages/phone_backup_offer_page.dart';
import 'package:quark/pages/phone_backup_page.dart';
import 'package:quark/pages/phone_backup_pending_page.dart';
import 'package:quark/pages/photo_backup_page.dart';
import 'package:quark/pages/photo_duplicates_page.dart';
import 'package:quark/pages/photo_storage_page.dart';
import 'package:quark/pages/photo_cleanup_page.dart';
import 'package:quark/pages/photo_collection_page.dart';
import 'package:quark/pages/photo_taken_span_page.dart';
import 'package:quark/pages/photo_trip_page.dart';
import 'package:quark/pages/photo_trips_page.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/pages/photo_locations_page.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/pages/plaintext_editor_page.dart';
import 'package:quark/pages/presentation_viewer_page.dart';
import 'package:quark/pages/privacy_page.dart';
import 'package:quark/pages/recover_page.dart';
import 'package:quark/pages/request_account_page.dart';
import 'package:quark/pages/settings_page.dart';
import 'package:quark/pages/drive_restore_page.dart';
import 'package:quark/pages/setup_page.dart';
import 'package:quark/pages/sheets_page.dart';
import 'package:quark/pages/slide_editor_page.dart';
import 'package:quark/pages/slide_present_page.dart';
import 'package:quark/pages/slides_page.dart';
import 'package:quark/pages/spreadsheet_editor_page.dart';
import 'package:quark/pages/updates_page.dart';
import 'package:quark/pages/terms_page.dart';
import 'package:quark/pages/trash_page.dart';
import 'package:quark/pages/vault_page.dart';
import 'package:quark/pages/videos_page.dart';
import 'package:quark/pages/videos_show_page.dart';
import 'package:quark/pages/workbook_viewer_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/code_viewer_files.dart';
import 'package:quark/utils/document_viewer_files.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/files_route_path_utils.dart';
import 'package:quark/utils/markdown_viewer_files.dart';
import 'package:quark/utils/gcode_viewer_files.dart';
import 'package:quark/utils/model_viewer_files.dart';
import 'package:quark/utils/presentation_viewer_files.dart';
import 'package:quark/utils/workbook_viewer_files.dart';
import 'package:quark_slides/quark_slides.dart' show Presentation;
import 'package:quark_widgets/quark_widgets.dart'
    show CalendarDates, ConnectionServiceAddress, QuarkAppBar, QuarkChatLayout;

// Route paths — use these constants everywhere instead of string literals.
class AppRoutes {
  static const files = '/files';

  /// Legacy alias. The file browser lived at /cirrus for the product's whole
  /// life, so external links and bookmarks exist. This redirects to [files].
  /// Like [health], [devices] and [jobs], it is permanent, so old bookmarks
  /// keep working.
  static const legacyCirrus = '/cirrus';

  /// A file's own viewer, for every kind without an editor of its own.
  /// e.g. /view/photos/2024/beach.jpg opens the photo viewer (#2328).
  static const viewFile = '/view';

  static const photos = '/photos';

  /// Photos that duplicate each other, a drill-down from Photos (#1666).
  static const photoDuplicates = '/photos/duplicates';

  /// Which devices have copied photos to the Quark and whether each one's
  /// photos are safely on it, a drill-down from Photos (#3569).
  static const photoBackup = '/photos/backup';

  /// Where the photo and video space went, a drill-down from Photos (#4189).
  static const photoStorage = '/photos/storage';

  /// Bursts, screenshots and very large videos to review for deletion, a
  /// drill-down from the storage view (#3500).
  static const photoCleanup = '/photos/cleanup';

  /// What this phone has backed up to the Quark and what failed (#4166), a
  /// drill-down from the Photos status line and Settings > Phone backup,
  /// reached with `context.push`.
  static const phoneBackup = '/photos/phone-backup';

  /// The phone's photos and videos that are not on the Quark yet, a
  /// drill-down from the Phone backup screen and the Photos banner (#4452).
  static const phoneBackupPending = '/photos/phone-backup/pending';

  /// The offer to turn on phone backup, opened once after a sign-in on a
  /// phone (#5571).
  static const phoneBackupOffer = '/welcome/phone-backup';

  /// [phoneBackupOffer], going on to [from] when it is answered with Not now.
  static String phoneBackupOfferFrom(String from) =>
      _from(phoneBackupOffer, from);

  /// The signed-in account's archived photos, a drill-down from Photos
  /// (#4487).
  static const photoArchive = '/photos/archive';

  /// The signed-in account's private photos, behind its password, a
  /// drill-down from Photos (#4487).
  static const photoPrivate = '/photos/private';

  /// Where the photos were taken, on a map (#3557), a drill-down from Photos.
  /// A position to center on travels as the route's `extra`, never in the
  /// URL.
  static const photoLocations = '/photos/locations';

  /// The signed-in account's trips, its photos grouped by where and when
  /// they were taken away from home, a drill-down from Photos (#4187).
  static const photoTrips = '/photos/trips';

  /// The photos taken in a span of time, a drill-down from a past calendar
  /// event's photos (#4830). Its `from`, `to` and `title` queries name it.
  static const photoTakenSpan = '/photos/taken';

  /// [photoTakenSpan] for [from] to [to], titled [title].
  /// e.g. photosTakenBetween(from, to, title: 'Recital') →
  /// '/photos/taken?from=2025-06-14T19:00:00.000Z&to=…&title=Recital'
  static String photosTakenBetween(
    DateTime from,
    DateTime to, {
    String title = '',
  }) => Uri(
    path: photoTakenSpan,
    queryParameters: {
      'from': from.toUtc().toIso8601String(),
      'to': to.toUtc().toIso8601String(),
      if (title.isNotEmpty) 'title': title,
    },
  ).toString();

  /// One trip's photos, a drill-down from [photoTrips].
  /// e.g. photoTrip('2025-06-12') → '/photos/trips/2025-06-12'
  static String photoTrip(String id) =>
      '$photoTrips/${Uri.encodeComponent(id)}';

  /// The query parameter naming the album the Photos page shows.
  static const photosAlbumParam = 'album';

  /// The music library (#3283). Its tabs have their own URLs, see
  /// [musicTab]; this bare path redirects to the first one.
  static const music = '/music';

  /// One tab of the Music page, e.g. musicTab(MusicTab.albums) →
  /// '/music/albums'.
  static String musicTab(MusicTab tab) => '$music/${tab.slug}';

  /// The Videos theater (#4709): the films and shows in the folders named
  /// Movies and TV. Its tabs have their own URLs, see [videosTab]; this bare
  /// path redirects to the first one.
  static const videos = '/videos';

  /// One tab of the Videos page, e.g. videosTab(VideosTab.tv) → '/videos/tv'.
  static String videosTab(VideosTab tab) => '$videos/${tab.slug}';

  /// One show's seasons and episodes, by its folder and drive, e.g.
  /// videosShow('TV/Harbor') → '/videos/show?path=TV%2FHarbor'. A drill-down
  /// from the TV tab.
  static String videosShow(String relPath, {String serial = ''}) => Uri(
    path: '$videos/show',
    queryParameters: {'path': relPath, if (serial.isNotEmpty) 'serial': serial},
  ).toString();

  /// One album's page, by its key, e.g. '/music/albums/3f2a…'. A drill-down
  /// reached with `context.go`, so it deep-links.
  static String musicAlbum(String albumKey) =>
      '$music/albums/${Uri.encodeComponent(albumKey)}';

  /// One album artist's page, e.g. musicArtist('Nina Simone') →
  /// '/music/artists/Nina%20Simone'.
  static String musicArtist(String name) =>
      '$music/artists/${Uri.encodeComponent(name)}';

  /// One user-owned playlist's detail page (#4371), e.g.
  /// musicPlaylist('Road Trip') → '/music/playlists/Road%20Trip'.
  static String musicPlaylist(String name) =>
      '$music/playlists/${Uri.encodeComponent(name)}';

  /// One user-owned smart playlist's detail page (#3001), e.g.
  /// musicSmartPlaylist('Played in the last month') →
  /// '/music/smart-playlists/Played%20in%20the%20last%20month'.
  static String musicSmartPlaylist(String name) =>
      '$music/smart-playlists/${Uri.encodeComponent(name)}';

  /// One classical composer's page (#2995), e.g.
  /// musicComposer('Ludwig van Beethoven') →
  /// '/music/composers/Ludwig%20van%20Beethoven'.
  static String musicComposer(String name) =>
      '$music/composers/${Uri.encodeComponent(name)}';

  /// One classical work's recordings page (#2995), e.g.
  /// musicWork('mb:...') → '/music/works/mb%3A...'.
  static String musicWork(String workKey) =>
      '$music/works/${Uri.encodeComponent(workKey)}';

  /// The household calendar (#1144). Its views have their own URLs, see
  /// [calendarView]; this bare path redirects to the one chosen in Settings,
  /// Week until the user picks another (#2521).
  static const calendar = '/calendar';

  /// The query parameter naming the date a calendar view shows,
  /// `yyyy-mm-dd`. Without it a view shows today.
  static const calendarDateParam = 'date';

  /// The query parameter that narrows the calendar to the signed-in person's
  /// events, `mine=true` (#2544).
  static const calendarMineParam = 'mine';

  /// The query parameter that narrows the calendar to one person's events,
  /// by username (#2544). A separate name from [calendarMineParam], so an
  /// account called "me" is not mistaken for the signed-in one.
  static const calendarPersonParam = 'person';

  /// The query parameter carrying the active calendar search text (#4825),
  /// preserved across reloads.
  static const calendarSearchParam = 'q';

  /// One calendar view around [date], e.g. calendarView(CalendarView.day,
  /// date: DateTime(2026, 9, 29)) → '/calendar/day?date=2026-09-29', narrowed
  /// to the signed-in person with [mine] or to [person], and optionally
  /// carrying an active search [query].
  static String calendarView(
    CalendarView view, {
    DateTime? date,
    bool mine = false,
    String? person,
    String? query,
  }) {
    final params = {
      if (date != null) calendarDateParam: CalendarDates.key(date),
      if (mine) calendarMineParam: 'true',
      if (!mine && person != null) calendarPersonParam: person,
      if (query != null && query.isNotEmpty) calendarSearchParam: query,
    };
    return Uri(
      path: '$calendar/${view.slug}',
      queryParameters: params.isEmpty ? null : params,
    ).toString();
  }

  static const trash = '/trash';

  /// The chat beta (#2421). On a wide window this bare path redirects to the
  /// default channel, [chatChannel] of `general`; on a narrow one it is the
  /// channel list (#4232).
  static const chat = '/chat';

  /// One chat channel by id, e.g. chatChannel('12') → '/chat/12'. `general`
  /// names the default channel; an id the account can't open falls back to
  /// it rather than to an error page. [branch] opens the side conversation
  /// of that message beside it (#4348): chatChannel('12', branch: '40') →
  /// '/chat/12?branch=40'. [message] scrolls directly to and highlights that
  /// message (#5500).
  static String chatChannel(
    String channelId, {
    String? branch,
    String? message,
  }) {
    final params = <String, String>{
      if (branch != null && branch.isNotEmpty) chatBranchParam: branch,
      if (message != null && message.isNotEmpty) chatMessageParam: message,
    };
    return Uri(
      path: '$chat/${Uri.encodeComponent(channelId)}',
      queryParameters: params.isEmpty ? null : params,
    ).toString();
  }

  /// Deep-link URL jumping directly to [messageId] in [channelId] (and
  /// optional side conversation [rootId]), used by private on-device message
  /// reminders (#5500): `/chat?channel=<channelId>&message=<messageId>`.
  static String chatMessageReminder(
    int channelId,
    int messageId, {
    int? rootId,
  }) => Uri(
    path: chat,
    queryParameters: {
      chatChannelParam: '$channelId',
      if (rootId != null) chatBranchParam: '$rootId',
      chatMessageParam: '$messageId',
    },
  ).toString();

  /// The query parameter naming a target channel on `/chat?channel=<id>`
  /// (#5500).
  static const chatChannelParam = 'channel';

  /// The query parameter naming the open side conversation on a chat
  /// channel's URL.
  static const chatBranchParam = 'branch';

  /// The query parameter naming a target message to scroll to and highlight on
  /// a chat URL (#5500).
  static const chatMessageParam = 'message';
  static const docs = '/docs';
  static const sheets = '/sheets';
  static const slides = '/slides';

  /// The Books page: every PDF and EPUB on the Quark (#1678). Its tabs have
  /// their own URLs, see [booksTab]; this bare path redirects to the first
  /// one.
  static const books = '/books';

  /// One tab of the Books page, e.g. booksTab(BooksTab.collections) →
  /// '/books/collections'.
  static String booksTab(BooksTab tab) => '$books/${tab.slug}';

  /// One of the reader's book collections by its id, e.g. '/books/collections/3'
  /// (#4895). A drill-down from the Collections tab, reached with
  /// `context.go`, so it deep-links.
  static String bookCollection(int id) =>
      '${booksTab(BooksTab.collections)}/$id';

  /// One author's books, e.g. bookAuthor('Jane Austen') →
  /// '/books/authors/Jane%20Austen' (#4893). The books that name no author
  /// are [unknownAuthorSegment], from an empty [name]. A drill-down from the
  /// Authors tab, reached with `context.go`, so it deep-links.
  static String bookAuthor(String name) =>
      '${booksTab(BooksTab.authors)}/'
      '${name.isEmpty ? unknownAuthorSegment : Uri.encodeComponent(name)}';

  /// The path segment of "Unknown author" in [bookAuthor]: a name no author
  /// writes.
  static const unknownAuthorSegment = '-';

  /// One series' books in series order, e.g. bookSeries('Little House') →
  /// '/books/series/Little%20House' (#4893).
  static String bookSeries(String name) =>
      '${booksTab(BooksTab.series)}/${Uri.encodeComponent(name)}';

  /// The Feeds page: subscribed RSS/Atom reader (#3716).
  static const feeds = '/feeds';

  /// The query parameter naming the feed [FeedsPage] opens directly (#3717).
  static const feedsFeedIdParam = 'feedId';

  /// Opens [feeds], optionally scoped to [feedId] (`/feeds?feedId=<id>`).
  static String feedsRoute({int? feedId}) => feedId != null && feedId > 0
      ? Uri(
          path: feeds,
          queryParameters: {feedsFeedIdParam: '$feedId'},
        ).toString()
      : feeds;
  static const vault = '/vault';

  /// Legacy alias. Quark admin was a page of its own here (#2351, #4213)
  /// until its tabs became sections of Settings (#5166). It and every tab
  /// under it redirect to the same section with the query kept, so bookmarks
  /// and the browser extension still land.
  static const admin = '/admin';

  /// Automatic Quark updates (#3113): current and available version, the
  /// automatic-updates switch, quiet-time schedule, manual check and
  /// postponement, and plain-language status. A drill-down from Settings'
  /// Maintenance section, gated to admins through [adminRoutes].
  static const settingsUpdates = '/settings/maintenance/updates';

  /// Settings > Maintenance > Display speaker (#5466): pairs the Bluetooth
  /// speaker a display kiosk plays music through. A drill-down gated to
  /// admins through [adminRoutes], like [settingsUpdates].
  static const displaySpeaker = '/settings/maintenance/display-speaker';

  /// Legacy alias. Quark admin was called System, at this path, before
  /// #4213. It redirects as [admin] does.
  static const system = '/system';

  /// Legacy alias. Health was its own page before the System page took it
  /// in as a tab (#2351), so links and bookmarks exist. This redirects to
  /// its tab with the query kept.
  static const health = '/health';

  /// Legacy alias for Quark admin's Storage tab, the drives. See [health].
  static const devices = '/devices';

  /// Legacy alias for Quark admin's Jobs tab. See [health].
  static const jobs = '/jobs';

  /// Legacy alias. The Users page (#1662) became the People tab (#4152); it
  /// and every path under it redirect there.
  static const users = '/users';

  /// The Settings page (#5166): on a phone, the list of its sections; on a
  /// wide window, that list beside the first section. Each section has its
  /// own URL, see [settingsTab].
  static const settings = '/settings';

  /// Delete account and, for admins, Reset this Quark (#2346). A drill-down
  /// from Settings' Account tab, reached with `context.push`.
  static const accountAndData = '/settings/account-and-data';

  /// The API explorer (#4077), every endpoint of the Quark's API with a way
  /// to call it as the signed-in user. A drill-down from Settings' About tab,
  /// reached with `context.push`, open to every signed-in user.
  static const apiExplorer = '/settings/api-explorer';

  /// Connect a phone (#2345): a QR code the phone's camera opens in the app.
  /// A drill-down from Settings' Account tab and the new owner's welcome on
  /// Files, reached with `context.push`.
  static const connectPhone = '/settings/connect-phone';

  /// Guided cloud provider data import wizard (#904). A drill-down from
  /// Settings' General tab and Account and data, reached with `context.push`.
  static const cloudImport = '/settings/import';

  /// Where a connect QR code opens in the app on a phone (#2345): its
  /// `quark://app/add-quark?...` link, routed by path. Open with no session
  /// and no Quark saved, since saving one is what it does. Not [connect], the
  /// pairing link Settings shows under Connect a device (#3217, #6091).
  static const addQuark = ConnectLink.path;

  /// Where a family member's invitation QR code or link opens (#4450):
  /// `quark://app/invite?...` or `/invite?c=...`. Open with no session and no
  /// Quark saved, since connecting and creating the account is what it does.
  static const invite = InviteLink.path;

  /// One-time Google Drive library import flow, a drill-down from Settings
  /// (#3985).
  static const googleDriveImport = '/settings/google-drive-import';

  /// One section of the Settings page, e.g.
  /// settingsTab(SettingsTab.device) → '/settings/device', where the
  /// backend hosts are managed.
  static String settingsTab(SettingsTab tab) => '$settings/${tab.slug}';
  static const setup = '/setup';

  /// The wizard that restores a Quark with no account from a backup drive
  /// (#5393). Under [setup], so it needs no session either.
  static const driveRestore = '/setup/restore';

  /// The query parameter on [login] that says the Quark was just restored.
  static const loginRestoredParam = 'restored';
  static const login = '/login';

  /// The query parameter on [login] carrying the location a signed-out
  /// visitor asked for, so signing in finishes the trip (#2500).
  static const loginFromParam = 'from';

  /// [login] remembering [from], the location a signed-out visitor asked
  /// for (#2500, #4120).
  static String loginFrom(String? from) => _from(login, from);

  /// [terms] remembering [from], so accepting them carries on to it, through
  /// sign-in if need be (#3257).
  static String termsFrom(String? from) => _from(terms, from);

  static String _from(String path, String? from) => from == null || from.isEmpty
      ? path
      : Uri(path: path, queryParameters: {loginFromParam: from}).toString();
  static const recover = '/recover';

  /// Alias for [recover]: the address people guess for password recovery
  /// (#2063). Redirects there with the query kept.
  static const forgotPassword = '/forgot-password';

  /// Asking this Quark for an account (#1908). Reachable without a session.
  static const requestAccount = '/request-account';

  /// Signing in a screen, such as a photo frame, from this phone (#3435). The
  /// QR code the screen shows opens it with its code in [displayCodeParam].
  /// It needs a session, so a signed-out phone signs in first and comes back.
  static const displaySignIn = '/display-sign-in';

  /// The query parameter on [displaySignIn] carrying the screen's code. The
  /// Quark keeps it out of its access log.
  static const displayCodeParam = 'displayCode';

  /// The query parameter on [displaySignIn], `1` when the screen asks to be
  /// unlocked rather than signed in (#4722).
  static const displayUnlockParam = 'unlock';

  /// The pairing link Settings shows under Connect a device (#3217, #6091),
  /// which checks the Quark's ID before saving it (#4873). Written out, it is
  /// the Quark's home address with its ID in `id`, for a laptop's browser. As a
  /// QR code it is `quark://app/connect?h=<home host>&id=<Quark ID>`, which a
  /// phone's camera opens in the app, routed by path like [addQuark]
  /// (`PairingLink`).
  static const connect = PairingLink.path;
  static const terms = '/terms';

  /// The in-app Privacy Policy and security disclosures (#3988). Always
  /// reachable without a host, accepted terms, or a session.
  static const privacy = '/privacy';

  /// The query parameter on [privacy] naming the disclosure section to jump
  /// to (for example `permissions` or `security`).
  static const privacySectionParam = 'section';

  /// [privacy] jumped directly to [section] (for example `permissions` or
  /// `security`).
  static String privacySection(String section) => Uri(
    path: privacy,
    queryParameters: {privacySectionParam: section},
  ).toString();
  static const plaintextEditor = '/edit';

  /// The read-only code viewer, `/code/<path>` (#2991).
  static const codeViewer = '/code';

  /// The rendered Markdown viewer, `/markdown/<path>` (#2987).
  static const markdownViewer = '/markdown';

  /// The 3D model viewer, `/model/<path>` (#2988).
  static const modelViewer = '/model';

  /// The G-code toolpath viewer, `/gcode/<path>` (#3229).
  static const gcodeViewer = '/gcode';

  /// The read-only document viewer, `/document/<path>` (#3265).
  static const documentViewer = '/document';

  /// The read-only workbook viewer, `/workbook/<path>` (#3272).
  static const workbookViewer = '/workbook';

  /// The read-only presentation viewer, `/presentation/<path>` (#3268).
  static const presentationViewer = '/presentation';

  /// The book reader, `/read/<path>`, for an EPUB (#4842).
  static const bookReader = '/read';

  /// The audiobook player, `/listen/<path>`, for a single-file `.m4b` or a
  /// one-book-per-folder audiobook (#4932).
  static const audiobook = '/listen';

  /// Percent-encode a file path for use in a URL, keeping `/` as the segment
  /// separator.
  ///
  /// go_router always reports the current location percent-encoded, so routes
  /// built here must be encoded too. Raw interpolation produced `/files/my
  /// doc.qdoc` while the live location read `/files/my%20doc.qdoc`, and every
  /// site that string-compares a built route against the live location then
  /// mismatched for any name containing a space (#1604).
  static String encodeFilePath(String path) {
    final clean = path.replaceAll(RegExp(r'^/+'), '');
    if (clean.isEmpty) {
      return clean;
    }
    return clean.split('/').map(Uri.encodeComponent).join('/');
  }

  /// Canonical form of [route] for comparison against the live go_router
  /// location. Both sides go through `Uri.parse`, so a route that differs only
  /// in percent-encoding still compares equal (#1604).
  static String canonicalRoute(String route) {
    try {
      return Uri.parse(route).toString();
    } on FormatException {
      return route;
    }
  }

  /// Build a URL for a specific plaintext file.
  /// e.g. plaintextEditorPath('notes/readme.txt') → '/edit/notes/readme.txt'
  /// Device serial is passed as a query param when non-empty.
  ///
  /// [from] is the location it is being opened from, for [editorOrigin]: Edit
  /// in a viewer passes the viewer, so Back returns to it (#3186).
  static String plaintextEditorPath(
    String path, {
    String? serial,
    String? from,
  }) => _editorUrl(
    '$plaintextEditor/${encodeFilePath(path)}',
    serial: serial,
    from: from,
  );

  /// Build a URL for a source, config or log file in the code viewer.
  /// e.g. codeViewerPath('app/main.go') → '/code/app/main.go'
  /// Device serial is passed as a query param when non-empty.
  static String codeViewerPath(String path, {String? serial, String? from}) =>
      _editorUrl(
        '$codeViewer/${encodeFilePath(path)}',
        serial: serial,
        from: from,
      );

  /// Build a URL for a Markdown file in the rendered viewer.
  /// e.g. markdownViewerPath('notes/readme.md') → '/markdown/notes/readme.md'
  /// Device serial is passed as a query param when non-empty.
  static String markdownViewerPath(
    String path, {
    String? serial,
    String? from,
  }) => _editorUrl(
    '$markdownViewer/${encodeFilePath(path)}',
    serial: serial,
    from: from,
  );

  /// Build a URL for an STL, OBJ, PLY, glTF or 3MF file in the 3D model
  /// viewer.
  /// e.g. modelViewerPath('prints/part.stl') → '/model/prints/part.stl'
  /// Device serial is passed as a query param when non-empty.
  static String modelViewerPath(String path, {String? serial, String? from}) =>
      _editorUrl(
        '$modelViewer/${encodeFilePath(path)}',
        serial: serial,
        from: from,
      );

  /// Build a URL for a G-code file in the toolpath viewer.
  /// e.g. gcodeViewerPath('prints/part.gcode') → '/gcode/prints/part.gcode'
  /// Device serial is passed as a query param when non-empty.
  static String gcodeViewerPath(String path, {String? serial, String? from}) =>
      _editorUrl(
        '$gcodeViewer/${encodeFilePath(path)}',
        serial: serial,
        from: from,
      );

  /// Build a URL for the read-only document viewer.
  /// e.g. documentViewerPath('papers/cv.docx') → '/document/papers/cv.docx'
  /// Device serial is passed as a query param when non-empty.
  static String documentViewerPath(
    String path, {
    String? serial,
    String? from,
  }) => _editorUrl(
    '$documentViewer/${encodeFilePath(path)}',
    serial: serial,
    from: from,
  );

  /// Build a URL for the read-only workbook viewer.
  /// e.g. workbookViewerPath('finances/budget.xlsx') → '/workbook/finances/budget.xlsx'
  /// Device serial is passed as a query param when non-empty.
  static String workbookViewerPath(
    String path, {
    String? serial,
    String? from,
  }) => _editorUrl(
    '$workbookViewer/${encodeFilePath(path)}',
    serial: serial,
    from: from,
  );

  /// Build a URL for the read-only presentation viewer (#3268), open at the
  /// [slide]th slide counting from 1 when given.
  /// e.g. presentationViewerPath('talks/q1.pptx') → '/presentation/talks/q1.pptx'
  /// Device serial is passed as a query param when non-empty.
  static String presentationViewerPath(
    String path, {
    String? serial,
    int? slide,
    String? from,
  }) => _editorUrl(
    '$presentationViewer/${encodeFilePath(path)}',
    serial: serial,
    slide: slide,
    from: from,
  );

  /// Build a URL for an EPUB in the book reader.
  /// e.g. bookReaderPath('books/treasure-island.epub') → '/read/books/treasure-island.epub'
  /// Device serial is passed as a query param when non-empty.
  ///
  /// [from] is the location it is being opened from, for [editorOrigin]:
  /// closing the book returns there, Books for a book opened in Books.
  /// [notebook] opens the book with its notebook showing (#5454).
  static String bookReaderPath(
    String path, {
    String? serial,
    String? from,
    bool notebook = false,
  }) => _editorUrl(
    '$bookReader/${encodeFilePath(path)}',
    serial: serial,
    from: from,
    notebook: notebook,
  );

  /// Build a URL for an audiobook (`.m4b` or audiobook folder) in the
  /// audiobook player (#4932).
  /// e.g. audiobookPath('Audiobooks/Dune') → '/listen/Audiobooks/Dune'
  static String audiobookPath(String path, {String? serial, String? from}) =>
      _editorUrl(
        '$audiobook/${encodeFilePath(path)}',
        serial: serial,
        from: from,
      );

  /// Build a deep-link URL that opens [path] in the correct viewer.
  /// e.g. viewFile('photos/beach.jpg') → '/view/photos/beach.jpg'
  /// Device serial is passed as a query param when non-empty.
  ///
  /// [from] is the location it is being opened from, for [editorOrigin]: the
  /// viewer closes back to it rather than to the file's folder (#1678).
  /// [notebook] opens a PDF with its notebook showing (#5454).
  static String viewFilePath(
    String path, {
    String? serial,
    String? from,
    bool notebook = false,
  }) => _editorUrl(
    '$viewFile/${encodeFilePath(path)}',
    serial: serial,
    from: from,
    notebook: notebook,
  );

  /// The Photos page showing the album [link] names (see `albumLink`), or All
  /// photos for null.
  /// e.g. photosAlbum('Summer Trip/Japan') → '/photos?album=Summer%20Trip/Japan'
  ///
  /// Everything but `/` is percent-encoded, so `&`, `#`, `+` and `%` in a name
  /// survive; `/` is legal in a query and stays readable in the address bar.
  static String photosAlbum(String? link) => link == null || link.isEmpty
      ? photos
      : '$photos?$photosAlbumParam='
            '${Uri.encodeComponent(link).replaceAll('%2F', '/')}';

  /// Build a deep-link URL for a given files path, with the drive it is on as
  /// a `serial` query param when non-empty (#3727).
  /// e.g. filesPath('photos/2024') → '/files/photos/2024'
  static String filesPath(String path, {String serial = ''}) {
    final clean = encodeFilePath(path);
    return _withSerial(clean.isEmpty ? files : '$files/$clean', serial);
  }

  /// Build the URL of a folder in the trash: `/trash/<trashName>/<path>`,
  /// with the device serial as a query param when non-empty, the way the
  /// editor routes carry it. Null is the trash root.
  /// e.g. trashFolder((serial: '', trashName: 'x_album', path: '2024'))
  ///   → '/trash/x_album/2024'
  static String trashFolder(TrashLocation? location) {
    if (location == null) return trash;
    final rest = location.path.isEmpty
        ? location.trashName
        : '${location.trashName}/${location.path}';
    final base = '$trash/${encodeFilePath(rest)}';
    return location.serial.isNotEmpty
        ? '$base?serial=${Uri.encodeQueryComponent(location.serial)}'
        : base;
  }

  /// Reads a [trashFolder] URL back: [rest] is everything after `/trash/`,
  /// already decoded by go_router. Null for an empty [rest], the root.
  static TrashLocation? parseTrashFolder(String rest, String serial) {
    final segments = rest.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    return (
      serial: serial,
      trashName: segments.first,
      path: segments.skip(1).join('/'),
    );
  }

  /// Build a URL for a specific document file.
  /// e.g. docFile('reports/q1.qdoc') → '/docs/reports/q1.qdoc'
  /// Device serial is passed as a query param when non-empty.
  ///
  /// [from] is the location it is being opened from, for [editorOrigin].
  static String docFile(String path, {String? serial, String? from}) =>
      _editorUrl('$docs/${encodeFilePath(path)}', serial: serial, from: from);

  /// Build a URL for a specific spreadsheet file.
  /// e.g. sheetFile('data/budget.qsheet') → '/sheets/data/budget.qsheet'
  ///
  /// [from] is the location it is being opened from, for [editorOrigin].
  static String sheetFile(String path, {String? serial, String? from}) =>
      _editorUrl('$sheets/${encodeFilePath(path)}', serial: serial, from: from);

  /// Build a URL for a specific presentation file, open at the [slide]th
  /// slide counting from 1 when given (#2900).
  /// e.g. slideFile('talks/q1.qslide') → '/slides/talks/q1.qslide'
  ///
  /// [from] is the location it is being opened from, for [editorOrigin].
  static String slideFile(
    String path, {
    String? serial,
    int? slide,
    String? from,
  }) => _editorUrl(
    '$slides/${encodeFilePath(path)}',
    serial: serial,
    slide: slide,
    from: from,
  );

  /// Build a URL presenting a presentation file (#1165), from the [slide]th
  /// slide counting from 1 when given.
  /// e.g. slidePresent('talks/q1.qslide', slide: 3)
  ///   → '/slides/talks/q1.qslide/present?slide=3'
  ///
  /// [from] is where the editor it was started from was opened, carried so
  /// ending the presentation hands it back to that editor.
  static String slidePresent(
    String path, {
    String? serial,
    int? slide,
    String? from,
  }) => _editorUrl(
    '$slides/${encodeFilePath(path)}/present',
    serial: serial,
    slide: slide,
    from: from,
  );

  /// [base] with the `?serial=`, `?slide=`, `?notebook=` and `?from=` the
  /// editor routes read, each only when given.
  static String _editorUrl(
    String base, {
    String? serial,
    int? slide,
    String? from,
    bool notebook = false,
  }) {
    final query = [
      if (serial != null && serial.isNotEmpty)
        'serial=${Uri.encodeQueryComponent(serial)}',
      if (slide != null) 'slide=$slide',
      if (notebook) '$notebookParam=1',
      // `/` is legal in a query and stays readable in the address bar, as in
      // [photosAlbum].
      if (from != null && from.isNotEmpty)
        '$editorFromParam='
            '${Uri.encodeQueryComponent(from).replaceAll('%2F', '/')}',
    ];
    return query.isEmpty ? base : '$base?${query.join('&')}';
  }

  /// The query parameter that opens a book or a PDF with its notebook of
  /// bookmarks, highlights and notes showing (#5454), as the Books page's
  /// Notes tab does.
  static const notebookParam = 'notebook';

  /// The query parameter on an editor's URL carrying the location it was
  /// opened from (#2403). An editor opened with `go`, a link or a reload has
  /// nothing underneath it to pop back to; this is how its back button still
  /// knows where the user came from.
  static const editorFromParam = 'from';

  /// Where the editor showing under [context] was opened from: the
  /// [editorFromParam] on its URL when that is a path inside the app, and null
  /// otherwise — a deep link, a pasted URL, or an origin somebody made up.
  /// Each editor falls back to its own answer for those.
  static String? editorOrigin(BuildContext context) => _inAppLocation(
    GoRouterState.of(context).uri.queryParameters[editorFromParam],
  );

  /// The files route for the folder that holds [filePath].
  /// e.g. containingFolder('reports/2024/q1.qdoc') → '/files/reports/2024'
  ///
  /// Where an editor lands when it is closed with nothing underneath it to pop
  /// back to — a deep link, a pasted URL, a link someone shared. Sending those
  /// to [files] instead put the user in the home folder however deep the
  /// document lived (#1749).
  ///
  /// [serial] names the device the file is on, carried as a query param when
  /// non-empty the way the editor routes carry it.
  static String containingFolder(String filePath, {String serial = ''}) =>
      _withSerial(filesPath(parentPath(filePath)), serial);

  /// Where a page showing [filePath] goes when it is closed with nothing
  /// underneath it: back where it was opened from ([editorOrigin]), and
  /// otherwise to the folder that holds the file ([containingFolder]).
  static String leaveFile(
    BuildContext context,
    String filePath, {
    String serial = '',
  }) => editorOrigin(context) ?? containingFolder(filePath, serial: serial);
}

/// A tab of a page whose tabs have their own URLs, `/<page>/<slug>`. Each such
/// page declares an enum of its tabs, in the order they show, implementing
/// this; see [tabbedRoutes].
abstract interface class RouteTab {
  /// The tab's URL segment: lowercase, stable, never shown to the user.
  String get slug;
}

/// The Music page's tabs (#3283, #4371, #2995). Songs is the whole library,
/// so it comes first; Composers and Works appear once classical tags exist.
enum MusicTab implements RouteTab {
  songs('songs'),
  albums('albums'),
  artists('artists'),
  genres('genres'),
  playlists('playlists'),
  composers('composers'),
  works('works');

  const MusicTab(this.slug);

  @override
  final String slug;
}

/// The Books page's tabs (#4893, #4895, #4918, #5454): every book, the books
/// by author and by series, the reader's own collections, the books the
/// reader has marked, and reading insights.
enum BooksTab implements RouteTab {
  library('library'),
  authors('authors'),
  series('series'),
  collections('collections'),
  notes('notes'),
  insights('insights');

  const BooksTab(this.slug);

  @override
  final String slug;
}

/// The Videos page's tabs (#4709): Movies, then TV.
enum VideosTab implements RouteTab {
  movies('movies'),
  tv('tv');

  const VideosTab(this.slug);

  @override
  final String slug;
}

/// The Settings page's sections (#2350, #5166, #5170, #5470), each with its
/// own URL.
///
/// Appearance, This device, Notifications, Apps, Account and About are this
/// device and this account. This device holds the backend hosts every "manage
/// hosts" link points at (and `/settings/general` redirects there). The rest
/// are the whole Quark's, a page of their own called Quark admin until
/// #5166: every one of them but Jobs is an admin's, see [adminRoutes].
enum SettingsTab implements RouteTab {
  appearance('appearance'),
  device('device'),
  notifications('notifications'),
  apps('apps'),
  account('account'),
  people('people'),
  storage('storage'),
  health('health'),
  jobs('jobs'),
  network('network'),
  maintenance('maintenance'),
  about('about');

  const SettingsTab(this.slug);

  @override
  final String slug;
}

/// The routes of a page at [path] whose [tabs] have their own URLs (#2349):
/// `<path>/<slug>` shows the page on that tab, and bare [path] or an unknown
/// slug redirects to the first tab with the query kept, since a stale link is
/// not a broken app.
///
/// [initialTab] names the tab those redirects land on instead of the first,
/// for a page whose opening tab is a setting (#2521) or depends on the
/// screen (#4231). It is read with the redirect's context on every redirect,
/// so a change applies to the next visit.
///
/// [builder] gets the tab to show and `onTabSelected`, which the page wires to
/// its `QuarkTabView`: it moves with `context.go`, never `push`, so the address
/// bar follows (see AGENTS.md, Navigation and routing).
///
/// Every tab is the one `<path>/:tab` route, and go_router keys a page by its
/// route pattern rather than its location, so switching tabs hands the new
/// tab to the page already on screen: its `State` survives and nothing is
/// loaded again. Keep the tabs in that one route for this to hold.
///
/// [keepQuery] carries the query across a tab switch, for a page whose query
/// is shared by every tab (the date the Calendar's views show).
List<GoRoute> tabbedRoutes<T extends RouteTab>({
  required String path,
  required List<T> tabs,
  required Widget Function(T tab, ValueChanged<T> onTabSelected) builder,
  bool keepQuery = false,
  T Function(BuildContext context)? initialTab,
}) {
  String firstTab(BuildContext context, GoRouterState state) => state.uri
      .replace(path: '$path/${(initialTab?.call(context) ?? tabs.first).slug}')
      .toString();
  return [
    GoRoute(path: path, redirect: firstTab),
    GoRoute(
      path: '$path/:tab',
      redirect: (context, state) {
        final slug = state.pathParameters['tab'];
        return tabs.any((tab) => tab.slug == slug)
            ? null
            : firstTab(context, state);
      },
      builder: (context, state) => builder(
        tabs.firstWhere((tab) => tab.slug == state.pathParameters['tab']),
        (tab) => context.go(
          keepQuery
              ? state.uri.replace(path: '$path/${tab.slug}').toString()
              : '$path/${tab.slug}',
        ),
      ),
    ),
  ];
}

/// The route presenting a `.qslide` (#1165): `/slides/<path>/present`, with
/// `?serial=` for a file on another drive and `?slide=N` to start at the Nth
/// slide (counting from 1, as [AppRoutes.slidePresent] writes it).
///
/// [builder] gets the file, the serial, the slide to start at counting from
/// 0, and the presentation the editor handed over in `extra` — null on a
/// link or a reload, where the page loads the file itself.
///
/// The editor's `/slides/:path(.*)` matches this URL too, and go_router takes
/// the first route that matches, so this one goes before it.
GoRoute slidePresentRoute({
  Widget Function(
        String filePath,
        String serial,
        int startIndex,
        Presentation? initial,
      )
      builder =
      _slidePresentPage,
}) => GoRoute(
  path: '${AppRoutes.slides}/:path(.*)/present',
  builder: (context, state) {
    final extra = state.extra;
    return builder(
      state.pathParameters['path'] ?? '',
      state.uri.queryParameters['serial'] ?? '',
      _slideIndex(state),
      extra is Presentation ? extra : null,
    );
  },
);

/// The route editing a `.qslide`: `/slides/<path>` — anything including
/// slashes — with `?serial=` for a file on another drive and `?slide=N` to
/// open at the Nth slide (counting from 1, as [AppRoutes.slideFile] writes
/// it), which is how ending a presentation lands on the slide it ended on
/// (#2900). Top-level for the same reason as /docs (#1749).
///
/// [builder] gets the file, the serial and the slide to open at counting
/// from 0.
GoRoute slideEditorRoute({
  Widget Function(String filePath, String serial, int startIndex) builder =
      _slideEditorPage,
}) => GoRoute(
  path: '${AppRoutes.slides}/:path(.*)',
  builder: (context, state) => builder(
    state.pathParameters['path'] ?? '',
    state.uri.queryParameters['serial'] ?? '',
    _slideIndex(state),
  ),
);

Widget _slideEditorPage(String filePath, String serial, int startIndex) =>
    SlideEditorPage(
      filePath: filePath,
      deviceSerial: serial,
      startIndex: startIndex,
    );

/// The `?slide=N` a slide route was given, counting from 0; 0 without one.
int _slideIndex(GoRouterState state) {
  final slide = int.tryParse(state.uri.queryParameters['slide'] ?? '');
  return slide == null ? 0 : slide - 1;
}

Widget _slidePresentPage(
  String filePath,
  String serial,
  int startIndex,
  Presentation? initial,
) => SlidePresentPage(
  filePath: filePath,
  deviceSerial: serial,
  startIndex: startIndex,
  initial: initial,
);

/// Everything that can invalidate the [authRedirect] gate.
///
/// A state change missing from this list leaves the gate stale until some
/// unrelated navigation happens to re-run it — which is how connecting to a
/// Quark used to show the terms page late (#1623).
final Listenable routerRefreshListenable = Listenable.merge([
  // A 401 clears the session token; redirect to login immediately.
  AppSettings.instance.sessionTokenNotifier,
  // Terms acceptance is per-Quark, so this flips both when the user accepts
  // and when the active host changes to one they haven't accepted for.
  AppSettings.instance.hasAcceptedTerms,
  // Connecting to (or switching) a Quark re-runs the terms/login gate right
  // away instead of on the next unrelated navigation (#1623).
  AppSettings.instance.activeHostNotifier,
  // An admin demoted while on an admin-only page is moved off it: the flag
  // changing re-runs the gate, which asks the Quark again (#1928).
  AppSettings.instance.isAdmin,
  // Granted apps changing moves a member off an app they lost live (#4114).
  AppSettings.instance.apps,
  // Somebody just signed in on a phone with backup off (#5571).
  PhoneBackupOfferController.instance.isOfferDue,
]);

/// The chat page for `/chat` and `/chat/:channelId` alike. One page key for
/// both, so moving between the channel list and a channel, or between
/// channels, hands the new id to the page already on screen rather than
/// building it, and loading its channels, again (#4232).
Page<void> _chatPage(BuildContext context, GoRouterState state) =>
    MaterialPage<void>(
      key: ChatPage.pageKey,
      child: ChatPage(
        channelId:
            state.pathParameters['channelId'] ??
            state.uri.queryParameters[AppRoutes.chatChannelParam],
        branchId: state.uri.queryParameters[AppRoutes.chatBranchParam],
        messageId: state.uri.queryParameters[AppRoutes.chatMessageParam],
      ),
    );

/// The Settings page for `/settings` and `/settings/:tab`. One page key for
/// both, so the page keeps its state between the list and a section, and
/// from one section to the next.
Page<void> _settingsPage(BuildContext context, GoRouterState state) {
  final slug = state.pathParameters['tab'];
  return MaterialPage<void>(
    key: SettingsPage.pageKey,
    child: SettingsPage(
      tab: SettingsTab.values.where((tab) => tab.slug == slug).firstOrNull,
      onTabSelected: (tab) => context.go(
        tab == null ? AppRoutes.settings : AppRoutes.settingsTab(tab),
      ),
      connectionService:
          state.uri.queryParameters[ConnectionServiceAddress.linkParam],
    ),
  );
}

/// The Settings page's routes (#5166, #5170): the bare path, the legacy
/// `/settings/general` redirect to `/settings/device` (where backend hosts
/// live), and one route per section.
final settingsRoutes = [
  GoRoute(path: AppRoutes.settings, pageBuilder: _settingsPage),
  GoRoute(
    path: '${AppRoutes.settings}/general',
    redirect: (_, state) => state.uri
        .replace(path: AppRoutes.settingsTab(SettingsTab.device))
        .toString(),
  ),
  GoRoute(
    path: '${AppRoutes.settings}/:tab',
    // A section that is gone or mistyped lands on the list with the query
    // kept, since a stale link is not a broken app.
    redirect: (_, state) =>
        SettingsTab.values.any((tab) => tab.slug == state.pathParameters['tab'])
        ? null
        : state.uri.replace(path: AppRoutes.settings).toString(),
    pageBuilder: _settingsPage,
  ),
];

/// Rebuilds a page from scratch when demo mode starts or ends under it, so
/// samples never stay on screen beside a real Quark's data (#5668).
Key get _demoKey => ValueKey(AppSettings.instance.demoMode.value);

/// Every route in the app. It opens on the login page, and [authRedirect] sends a visitor who is signed out, or
/// has not accepted the terms, to the page that fixes it.
final router = GoRouter(
  // The login page is the landing page (#1639). It is the one route that is
  // always reachable, and it owns host management, so a user pointed at a
  // Quark they can't reach can still fix it instead of being stuck.
  initialLocation: AppRoutes.login,
  redirect: authRedirect,
  refreshListenable: routerRefreshListenable,
  routes: [
    GoRoute(
      path: AppRoutes.files,
      builder: (context, state) => const FileBrowserPage(),
      routes: [
        GoRoute(
          // Matches /files/<anything>, including slashes.
          // Always renders FileBrowserPage so go_router owns the page and
          // URL changes (back, go-up, breadcrumb) correctly trigger
          // didUpdateWidget. FileBrowserPage._openPendingFile stats the path
          // and launches the right viewer for files.
          path: ':path(.*)',
          builder: (context, state) {
            // go_router already percent-decodes path parameters, so this is
            // the real path — decoding again threw for names containing '%'
            // and silently mangled a literal '%20' (#1604).
            final filePath = state.pathParameters['path'] ?? '';
            return FileBrowserPage(
              initialPath: filePath,
              deviceSerial: state.uri.queryParameters['serial'] ?? '',
            );
          },
        ),
      ],
    ),
    GoRoute(
      // Matches /view/<anything including slashes>: the file's own viewer, so
      // a reload or a shared link reopens it and browser back closes it
      // (#2328). Kinds with an editor, folders and archives go where they
      // open instead.
      path: '${AppRoutes.viewFile}/:path(.*)',
      redirect: (context, state) => viewFileRedirect(
        state.pathParameters['path'] ?? '',
        state.uri.queryParameters['serial'],
        from: state.uri.queryParameters[AppRoutes.editorFromParam],
      ),
      builder: (context, state) => FileViewerPage(
        // Keyed by file, so going from one file to another opens the other.
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        serial: state.uri.queryParameters['serial'] ?? '',
        openNotebook: state.uri.queryParameters.containsKey(
          AppRoutes.notebookParam,
        ),
      ),
    ),
    GoRoute(
      // /cirrus/:path redirects to /files/:path. The browser lived at /cirrus
      // before the rename, so old links and bookmarks must keep resolving.
      path: '${AppRoutes.legacyCirrus}/:path(.*)',
      redirect: (context, state) => _withSerial(
        AppRoutes.filesPath(state.pathParameters['path'] ?? ''),
        state.uri.queryParameters['serial'],
      ),
    ),
    GoRoute(
      // Bare /cirrus → /files.
      path: AppRoutes.legacyCirrus,
      redirect: (context, state) => AppRoutes.files,
    ),
    GoRoute(
      path: AppRoutes.photos,
      // An album opens in place, named by the query so reload and a shared
      // link land on it. The page resolves the value once albums load
      // (#1916).
      builder: (context, state) => PhotosPage(
        key: _demoKey,
        album: state.uri.queryParameters[AppRoutes.photosAlbumParam],
      ),
      routes: [
        GoRoute(
          path: 'duplicates',
          builder: (context, state) => const PhotoDuplicatesPage(),
        ),
        GoRoute(
          path: 'backup',
          builder: (context, state) => const PhotoBackupPage(),
        ),
        GoRoute(
          path: 'storage',
          builder: (context, state) => const PhotoStoragePage(),
        ),
        GoRoute(
          path: 'cleanup',
          builder: (context, state) => const PhotoCleanupPage(),
        ),
        GoRoute(
          path: 'phone-backup',
          builder: (context, state) => const PhoneBackupPage(),
          routes: [
            GoRoute(
              path: 'pending',
              builder: (context, state) => const PhoneBackupPendingPage(),
            ),
          ],
        ),
        GoRoute(
          path: 'archive',
          builder: (context, state) =>
              const PhotoCollectionPage(collection: PhotoMark.archived),
        ),
        GoRoute(
          path: 'private',
          builder: (context, state) =>
              const PhotoCollectionPage(collection: PhotoMark.private),
        ),
        GoRoute(
          path: 'locations',
          builder: (context, state) =>
              PhotoLocationsPage(focus: state.extra as LatLng?),
        ),
        GoRoute(
          path: 'taken',
          builder: (context, state) {
            final query = state.uri.queryParameters;
            DateTime at(String name) =>
                DateTime.tryParse(query[name] ?? '')?.toLocal() ??
                DateTime.now();
            return PhotoTakenSpanPage(
              from: at('from'),
              to: at('to'),
              title: query['title'] ?? '',
            );
          },
        ),
        GoRoute(
          path: 'trips',
          builder: (context, state) => const PhotoTripsPage(),
          routes: [
            GoRoute(
              path: ':id',
              builder: (context, state) =>
                  PhotoTripPage(tripId: state.pathParameters['id'] ?? ''),
            ),
          ],
        ),
      ],
    ),
    // Three segments, so neither detail page is taken for a tab.
    GoRoute(
      path: '${AppRoutes.music}/albums/:albumKey',
      builder: (context, state) =>
          MusicAlbumPage(albumKey: state.pathParameters['albumKey']!),
    ),
    GoRoute(
      path: '${AppRoutes.music}/artists/:name',
      builder: (context, state) =>
          MusicArtistPage(name: state.pathParameters['name']!),
    ),
    GoRoute(
      path: '${AppRoutes.music}/playlists/:name',
      builder: (context, state) =>
          MusicPlaylistPage(name: state.pathParameters['name']!),
    ),
    GoRoute(
      path: '${AppRoutes.music}/smart-playlists/:name',
      builder: (context, state) =>
          SmartPlaylistPage(name: state.pathParameters['name']!),
    ),
    GoRoute(
      path: '${AppRoutes.music}/composers/:name',
      builder: (context, state) =>
          ClassicalComposerPage(name: state.pathParameters['name']!),
    ),
    GoRoute(
      path: '${AppRoutes.music}/works/:workKey',
      builder: (context, state) =>
          ClassicalWorkPage(workKey: state.pathParameters['workKey']!),
    ),
    // Before the tabs, whose `/videos/:tab` would take "show" for a tab.
    GoRoute(
      path: '${AppRoutes.videos}/show',
      builder: (context, state) => VideosShowPage(
        relPath: state.uri.queryParameters['path'] ?? '',
        serial: state.uri.queryParameters['serial'] ?? '',
      ),
    ),
    ...tabbedRoutes(
      path: AppRoutes.videos,
      tabs: VideosTab.values,
      builder: (tab, onTabSelected) =>
          VideosPage(tab: tab, onTabSelected: onTabSelected),
    ),
    ...tabbedRoutes(
      path: AppRoutes.music,
      tabs: MusicTab.values,
      builder: (tab, onTabSelected) =>
          MusicPage(key: _demoKey, tab: tab, onTabSelected: onTabSelected),
    ),
    GoRoute(
      path: AppRoutes.trash,
      builder: (context, state) => const TrashPage(),
      routes: [
        GoRoute(
          // Matches /trash/<trashName>/<path inside it>, a folder being
          // browsed in the trash. Nested like /files/:path so opening a
          // folder, going up and the browser back button all move through
          // go_router, and a deep link lands on the folder.
          path: ':path(.*)',
          builder: (context, state) => TrashPage(
            location: AppRoutes.parseTrashFolder(
              state.pathParameters['path'] ?? '',
              state.uri.queryParameters['serial'] ?? '',
            ),
          ),
        ),
      ],
    ),
    GoRoute(
      path: AppRoutes.chat,
      // A `/chat?channel=<id>&message=<id>` reminder deep link opens that
      // channel on every viewport (#5500). Otherwise a narrow window opens on
      // the channel list (#4232) and a wide one shows the list beside general.
      redirect: (context, state) {
        final channelQuery =
            state.uri.queryParameters[AppRoutes.chatChannelParam];
        if (channelQuery != null && channelQuery.isNotEmpty) {
          return AppRoutes.chatChannel(
            channelQuery,
            branch: state.uri.queryParameters[AppRoutes.chatBranchParam],
            message: state.uri.queryParameters[AppRoutes.chatMessageParam],
          );
        }
        final view = View.of(context);
        final width = view.physicalSize.width / view.devicePixelRatio;
        if (width < QuarkChatLayout.collapseBreakpoint) return null;
        return state.uri
            .replace(
              path: AppRoutes.chatChannel(ChatController.defaultChannelSlug),
            )
            .toString();
      },
      pageBuilder: _chatPage,
    ),
    GoRoute(path: '${AppRoutes.chat}/:channelId', pageBuilder: _chatPage),
    GoRoute(
      path: AppRoutes.docs,
      builder: (context, state) => const DocsPage(),
    ),
    GoRoute(
      // Matches /docs/<anything including slashes> — opens the doc editor.
      //
      // Top-level, not nested under /docs, and the same for /sheets below —
      // matching how /edit already declares the plaintext editor. A nested
      // editor route makes go_router build the section list underneath every
      // editor, so a deep link the user never navigated to still answers
      // "back" with a page they never visited, and leaving the editor left the
      // folder the document lives in entirely (#1749). The lists open an
      // editor with `openFilePage`, which keeps the list itself underneath;
      // for a link or a reload, where it was opened from rides in `?from=`
      // (#2403).
      path: '${AppRoutes.docs}/:path(.*)',
      builder: (context, state) {
        final filePath = state.pathParameters['path'] ?? '';
        final serial = state.uri.queryParameters['serial'] ?? '';
        return DocumentEditorPage(
          filePath: filePath,
          deviceSerial: serial,
          // `extra: true` from a create flow opens the new doc editable (#1568).
          startInEditMode: state.extra == true,
        );
      },
    ),
    GoRoute(
      path: AppRoutes.sheets,
      builder: (context, state) => const SheetsPage(),
    ),
    GoRoute(
      // Matches /sheets/<anything including slashes> — opens the sheet editor.
      path: '${AppRoutes.sheets}/:path(.*)',
      builder: (context, state) {
        final filePath = state.pathParameters['path'] ?? '';
        final serial = state.uri.queryParameters['serial'] ?? '';
        return SpreadsheetEditorPage(filePath: filePath, deviceSerial: serial);
      },
    ),
    GoRoute(
      path: AppRoutes.slides,
      builder: (context, state) => const SlidesPage(),
    ),
    ...tabbedRoutes(
      path: AppRoutes.books,
      tabs: BooksTab.values,
      builder: (tab, onTabSelected) =>
          BooksPage(tab: tab, onTabSelected: onTabSelected),
    ),
    // Three segments, so it is never taken for a tab.
    GoRoute(
      path: '${AppRoutes.booksTab(BooksTab.collections)}/:id',
      redirect: (context, state) =>
          int.tryParse(state.pathParameters['id'] ?? '') == null
          ? AppRoutes.booksTab(BooksTab.collections)
          : null,
      builder: (context, state) =>
          BookCollectionPage(id: int.parse(state.pathParameters['id']!)),
    ),
    GoRoute(
      path: '${AppRoutes.booksTab(BooksTab.authors)}/:name',
      builder: (context, state) {
        final name = state.pathParameters['name'] ?? '';
        return BookGroupPage(
          key: ValueKey(state.uri.path),
          kind: BookGroupKind.author,
          name: name == AppRoutes.unknownAuthorSegment ? '' : name,
        );
      },
    ),
    GoRoute(
      path: '${AppRoutes.booksTab(BooksTab.series)}/:name',
      builder: (context, state) => BookGroupPage(
        key: ValueKey(state.uri.path),
        kind: BookGroupKind.series,
        name: state.pathParameters['name'] ?? '',
      ),
    ),
    GoRoute(
      path: AppRoutes.feeds,
      builder: (context, state) {
        final rawFeedId = state.uri.queryParameters[AppRoutes.feedsFeedIdParam];
        final feedId = rawFeedId == null ? null : int.tryParse(rawFeedId);
        return FeedsPage(
          initialFeedId: feedId != null && feedId > 0 ? feedId : null,
        );
      },
    ),
    slidePresentRoute(),
    slideEditorRoute(),
    ...tabbedRoutes(
      path: AppRoutes.calendar,
      tabs: CalendarView.values,
      keepQuery: true,
      initialTab: (context) => CalendarView.opening(
        AppSettings.instance.defaultCalendarView.value,
        phone: QuarkAppBar.isCompact(context),
      ),
      builder: (view, onViewSelected) => CalendarPage(
        key: _demoKey,
        view: view,
        onViewSelected: onViewSelected,
      ),
    ),
    GoRoute(
      path: AppRoutes.vault,
      builder: (context, state) => const VaultPage(),
    ),
    // Three segments, so `/settings/:tab` never swallows it. Admin-gated
    // through `adminRoutes` because it sits under `/settings/maintenance`.
    GoRoute(
      path: AppRoutes.settingsUpdates,
      builder: (context, state) => const UpdatesPage(),
    ),
    GoRoute(
      path: AppRoutes.displaySpeaker,
      builder: (context, state) => const DisplaySpeakerPage(),
    ),
    // The old Settings tabs among these aliases, and the drill-downs below,
    // go before the Settings sections: go_router takes the first match, and
    // `/settings/:tab` would redirect these unknown slugs to the list.
    ...adminAliases,
    GoRoute(
      path: AppRoutes.accountAndData,
      builder: (context, state) => const AccountAndDataPage(),
    ),
    GoRoute(
      path: AppRoutes.apiExplorer,
      builder: (context, state) => const ApiExplorerPage(),
    ),
    GoRoute(
      path: AppRoutes.connectPhone,
      builder: (context, state) => const ConnectPhonePage(),
    ),
    GoRoute(
      path: AppRoutes.cloudImport,
      builder: (context, state) => const CloudImportPage(),
    ),
    GoRoute(
      path: AppRoutes.googleDriveImport,
      builder: (context, state) => const GoogleDriveImportPage(),
    ),
    ...settingsRoutes,
    GoRoute(
      path: AppRoutes.setup,
      builder: (context, state) => SetupPage(
        onSetupComplete: () {
          // Finishing the wizard is what earns the welcome card (#2022). The
          // flag is set before the await inside, so Files sees it at once.
          AppSettings.instance.welcomeNewOwner();
          context.go(AppRoutes.files);
        },
      ),
    ),
    GoRoute(
      path: AppRoutes.phoneBackupOffer,
      // Only a phone has photos to back up (#5571).
      redirect: (context, state) => PhoneBackupController.runsOnPhone()
          ? null
          : destinationAfterSignIn(null),
      builder: (context, state) => PhoneBackupOfferPage(
        from: state.uri.queryParameters[AppRoutes.loginFromParam],
      ),
    ),
    GoRoute(
      path: AppRoutes.driveRestore,
      builder: (context, state) =>
          DriveRestorePage(serial: state.uri.queryParameters['drive']),
    ),
    GoRoute(
      path: AppRoutes.login,
      builder: (context, state) {
        final params = state.uri.queryParameters;
        return LoginPage(
          onLoginSuccess: () => context.go(
            destinationAfterSignIn(params[AppRoutes.loginFromParam]),
          ),
          initialUsername: params['username'],
          // A password reset lands here and used to say nothing at all
          // (#2029). The query carries it rather than `extra` so the news
          // survives the reload a browser may do on the way.
          notice: params['reset'] == '1'
              ? 'Password updated. Sign in with your new password.'
              : params[AppRoutes.loginRestoredParam] == '1'
              ? Errors.driveRestoreSignIn
              : null,
        );
      },
    ),
    GoRoute(
      path: AppRoutes.recover,
      builder: (context, state) =>
          RecoverPage(initialUsername: state.uri.queryParameters['username']),
    ),
    GoRoute(
      path: AppRoutes.forgotPassword,
      redirect: (context, state) =>
          state.uri.replace(path: AppRoutes.recover).toString(),
    ),
    GoRoute(
      path: AppRoutes.requestAccount,
      builder: (context, state) => const RequestAccountPage(),
    ),
    GoRoute(
      path: AppRoutes.connect,
      redirect: (context, state) => state.uri.queryParameters.containsKey('id')
          ? null
          : destinationAfterSignIn(null),
      // Keyed by the link, so scanning another Quark's code while this page
      // shows pairs with that one rather than keeping the first (#6091).
      builder: (context, state) =>
          PairQuarkPage(key: ValueKey(state.uri.toString()), uri: state.uri),
    ),
    GoRoute(
      path: AppRoutes.displaySignIn,
      builder: (context, state) => DisplaySignInPage(
        code: state.uri.queryParameters[AppRoutes.displayCodeParam],
        unlock: state.uri.queryParameters[AppRoutes.displayUnlockParam] == '1',
      ),
    ),
    GoRoute(
      path: AppRoutes.addQuark,
      builder: (context, state) => ConnectPage(uri: state.uri),
    ),
    GoRoute(
      path: AppRoutes.invite,
      builder: (context, state) => InvitePage(uri: state.uri),
    ),
    GoRoute(path: AppRoutes.terms, builder: (context, _) => const TermsPage()),
    GoRoute(
      path: AppRoutes.privacy,
      builder: (context, state) => PrivacyPage(
        initialSection:
            state.uri.queryParameters[AppRoutes.privacySectionParam],
      ),
    ),
    GoRoute(
      // Matches /edit/<anything including slashes> — opens the plaintext editor.
      path: '${AppRoutes.plaintextEditor}/:path(.*)',
      builder: (context, state) {
        final filePath = state.pathParameters['path'] ?? '';
        final serial = state.uri.queryParameters['serial'] ?? '';
        return PlaintextEditorPage(filePath: filePath, deviceSerial: serial);
      },
    ),
    GoRoute(
      // Matches /code/<anything including slashes> — opens the code viewer.
      path: '${AppRoutes.codeViewer}/:path(.*)',
      builder: (context, state) => CodeViewerPage(
        // Keyed by file, so going from one file to another starts a new read.
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        deviceSerial: state.uri.queryParameters['serial'] ?? '',
      ),
    ),
    GoRoute(
      // Matches /markdown/<anything including slashes> — the Markdown viewer.
      path: '${AppRoutes.markdownViewer}/:path(.*)',
      builder: (context, state) => MarkdownViewerPage(
        // Keyed by file, so following a link to another file starts afresh.
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        deviceSerial: state.uri.queryParameters['serial'] ?? '',
      ),
    ),
    GoRoute(
      // Matches /model/<anything including slashes> — the 3D model viewer.
      path: '${AppRoutes.modelViewer}/:path(.*)',
      builder: (context, state) => ModelViewerPage(
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        deviceSerial: state.uri.queryParameters['serial'] ?? '',
      ),
    ),
    GoRoute(
      // Matches /gcode/<anything including slashes> — the toolpath viewer.
      path: '${AppRoutes.gcodeViewer}/:path(.*)',
      builder: (context, state) => GcodeViewerPage(
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        deviceSerial: state.uri.queryParameters['serial'] ?? '',
      ),
    ),
    GoRoute(
      // Matches /read/<anything including slashes>: an EPUB or comic archive
      // (.cbz, .cbr, .cb7, .cbt) in the book reader, so a reload or a shared
      // link opens the same book.
      path: '${AppRoutes.bookReader}/:path(.*)',
      builder: (context, state) {
        final filePath = state.pathParameters['path'] ?? '';
        final deviceSerial = state.uri.queryParameters['serial'] ?? '';
        if (fileKindForName(filePath) == FileKind.cbz) {
          return ComicReaderPage(
            key: ValueKey(state.uri.toString()),
            filePath: filePath,
            deviceSerial: deviceSerial,
          );
        }
        return BookReaderPage(
          key: ValueKey(state.uri.toString()),
          filePath: filePath,
          deviceSerial: deviceSerial,
          openNotebook: state.uri.queryParameters.containsKey(
            AppRoutes.notebookParam,
          ),
        );
      },
    ),
    GoRoute(
      // Matches /listen/<anything including slashes>: a single-file or folder
      // audiobook in the audiobook player (#4932).
      path: '${AppRoutes.audiobook}/:path(.*)',
      builder: (context, state) => AudiobookPlayerPage(
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        deviceSerial: state.uri.queryParameters['serial'] ?? '',
      ),
    ),
    GoRoute(
      // Matches /document/<anything including slashes> — the read-only
      // document viewer.
      path: '${AppRoutes.documentViewer}/:path(.*)',
      builder: (context, state) => DocumentViewerPage(
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        deviceSerial: state.uri.queryParameters['serial'] ?? '',
      ),
    ),
    GoRoute(
      // Matches /workbook/<anything including slashes> — the read-only
      // workbook viewer.
      path: '${AppRoutes.workbookViewer}/:path(.*)',
      builder: (context, state) => WorkbookViewerPage(
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        deviceSerial: state.uri.queryParameters['serial'] ?? '',
      ),
    ),
    GoRoute(
      // Matches /presentation/<anything including slashes> — the read-only
      // presentation viewer.
      path: '${AppRoutes.presentationViewer}/:path(.*)',
      builder: (context, state) => PresentationViewerPage(
        key: ValueKey(state.uri.toString()),
        filePath: state.pathParameters['path'] ?? '',
        deviceSerial: state.uri.queryParameters['serial'] ?? '',
        startIndex: _slideIndex(state),
      ),
    ),
  ],
  errorBuilder: (context, state) =>
      Scaffold(body: Center(child: Text('Page not found: ${state.uri}'))),
);

/// Where `/view/[path]` belongs instead, or null when [FileViewerPage] shows
/// it. Docs, sheets and presentations have editors at their own URLs when the
/// account holds the matching app grant ([grantedApps], defaulting to
/// [AppSettings.effectiveApps]); without that grant they stay on `/view` so
/// the generic viewer offers Download and Open with… (#4119). Source and plain
/// text open in the code viewer, Markdown rendered, 3D models in the model
/// viewer, G-code in the toolpath viewer, Word, OpenDocument and RTF documents
/// in the document viewer, EPUBs in the book reader; a folder or an archive
/// is browsed in Files. [serial] rides along to whichever it is, and [from],
/// where it was opened from, to a page that closes back there.
String? viewFileRedirect(
  String path,
  String? serial, {
  String? from,
  Set<String>? grantedApps,
}) {
  final folder = AppRoutes.filesPath(path);
  if (!isLikelyFilePath(path)) return _withSerial(folder, serial);
  if (fileKindForName(path) == FileKind.archive) {
    return _withSerial(folder, serial);
  }
  return viewerRouteFor(
    path,
    serial: serial,
    from: from,
    grantedApps: grantedApps,
  );
}

/// The URL of the page of its own that opens the file at [path], or null for
/// a kind [FileViewerPage] shows at `/view`. Source and plain text open in the
/// code viewer, Markdown rendered, 3D models in the model viewer, G-code in
/// the toolpath viewer, Word, OpenDocument and RTF documents in the document
/// viewer, EPUBs in the book reader (#4842), and docs, sheets and
/// presentations in their editors when the account holds that app in
/// [grantedApps] (defaulting to [AppSettings.effectiveApps]) (#4119). [from]
/// is where the file is opened from, for [AppRoutes.editorOrigin].
String? viewerRouteFor(
  String path, {
  String? serial,
  String? from,
  Set<String>? grantedApps,
}) {
  final apps = grantedApps ?? AppSettings.instance.effectiveApps;
  final name = path.substring(path.lastIndexOf('/') + 1);
  if (opensInCodeViewer(name)) {
    return AppRoutes.codeViewerPath(path, serial: serial, from: from);
  }
  if (opensInMarkdownViewer(name)) {
    return AppRoutes.markdownViewerPath(path, serial: serial, from: from);
  }
  if (opensInModelViewer(name)) {
    return AppRoutes.modelViewerPath(path, serial: serial, from: from);
  }
  if (opensInGcodeViewer(name)) {
    return AppRoutes.gcodeViewerPath(path, serial: serial, from: from);
  }
  if (opensInDocumentViewer(name)) {
    return AppRoutes.documentViewerPath(path, serial: serial, from: from);
  }
  if (opensInWorkbookViewer(name)) {
    return AppRoutes.workbookViewerPath(path, serial: serial, from: from);
  }
  if (opensInPresentationViewer(name)) {
    return AppRoutes.presentationViewerPath(path, serial: serial, from: from);
  }
  if (name.toLowerCase().endsWith('.m4b')) {
    return AppRoutes.audiobookPath(path, serial: serial, from: from);
  }
  return switch (fileKindForName(name)) {
    FileKind.epub ||
    FileKind.cbz => AppRoutes.bookReaderPath(path, serial: serial, from: from),
    FileKind.qdoc when apps.contains(AppId.docs) => AppRoutes.docFile(
      path,
      serial: serial,
      from: from,
    ),
    FileKind.qsheet when apps.contains(AppId.sheets) => AppRoutes.sheetFile(
      path,
      serial: serial,
      from: from,
    ),
    FileKind.qslide when apps.contains(AppId.slides) => AppRoutes.slideFile(
      path,
      serial: serial,
      from: from,
    ),
    _ => null,
  };
}

String _withSerial(String base, String? serial) =>
    serial != null && serial.isNotEmpty
    ? '$base?serial=${Uri.encodeQueryComponent(serial)}'
    : base;

/// How the app asks the Quark whether it has been set up yet.
///
/// Used by the gate below and by the login page, which offers its setup link
/// only where it leads somewhere (#2030). A `var` so tests can make the probe
/// fail on demand: the unreachable-Quark paths are otherwise only reachable
/// with a real server to take down.
Future<AuthStatus> Function() authStatusProbe = AuthService.checkStatus;

/// Old paths for what is now a section of Settings, each redirecting
/// straight to that section with the query kept, so links and bookmarks
/// still land in one hop (#2351, #4152, #4213, #5166). Health, Devices and
/// Jobs were pages of their own; then they, the Users page and Settings'
/// Updates and Features tabs were tabs of one page, at `/system` until #4213
/// and at `/admin` until #5166. A section's own gate in [adminRoutes] still
/// applies where they land.
final adminAliases = [
  for (final (legacy, tab) in [
    (AppRoutes.health, SettingsTab.health),
    (AppRoutes.devices, SettingsTab.storage),
    (AppRoutes.jobs, SettingsTab.jobs),
    (AppRoutes.users, SettingsTab.people),
    ('${AppRoutes.users}/:rest(.*)', SettingsTab.people),
    ('${AppRoutes.settings}/updates', SettingsTab.maintenance),
    ('${AppRoutes.settings}/features', SettingsTab.maintenance),
    for (final page in [AppRoutes.admin, AppRoutes.system]) ...[
      // The old page opened on Health.
      (page, SettingsTab.health),
      for (final tab in _quarkTabs) ('$page/${tab.slug}', tab),
      // An old path no tab answered to went to the first tab as well.
      ('$page/:rest(.*)', SettingsTab.health),
    ],
  ])
    GoRoute(
      path: legacy,
      redirect: (_, state) =>
          state.uri.replace(path: AppRoutes.settingsTab(tab)).toString(),
    ),
];

/// The Settings sections that belong to the whole Quark: the tabs of the
/// Quark admin page before #5166.
const _quarkTabs = [
  SettingsTab.health,
  SettingsTab.people,
  SettingsTab.storage,
  SettingsTab.network,
  SettingsTab.maintenance,
  SettingsTab.jobs,
];

/// Pages only an admin can use, with everything under them. [authRedirect]
/// sends anyone else to [AppRoutes.files]; the Quark refuses their requests
/// either way.
///
/// Every Settings section that looks after the whole Quark is an admin's
/// (#4151, #4152), but Jobs. Jobs stays open: the jobs badge sends every
/// account there to watch its own uploads and jobs. The old Quark admin,
/// System and Users paths redirect into these sections and are gated there.
final adminRoutes = {
  for (final tab in _quarkTabs)
    if (tab != SettingsTab.jobs) AppRoutes.settingsTab(tab),
};

/// Canonical priority order used to choose an account's automatic landing
/// page (#4114), falling back to [AppRoutes.settings] when none is granted.
const _landingOrder = [
  (AppId.files, AppRoutes.files),
  (AppId.photos, AppRoutes.photos),
  (AppId.music, AppRoutes.music),
  (AppId.videos, AppRoutes.videos),
  (AppId.calendar, AppRoutes.calendar),
  (AppId.docs, AppRoutes.docs),
  (AppId.sheets, AppRoutes.sheets),
  (AppId.slides, AppRoutes.slides),
  (AppId.books, AppRoutes.books),
  (AppId.chat, AppRoutes.chat),
  (AppId.vault, AppRoutes.vault),
  (AppId.feeds, AppRoutes.feeds),
];

const _routeAppRules = <(Set<String>, Set<String>)>[
  (
    {
      AppRoutes.files,
      AppRoutes.legacyCirrus,
      AppRoutes.trash,
      AppRoutes.plaintextEditor,
      AppRoutes.codeViewer,
      AppRoutes.markdownViewer,
      AppRoutes.modelViewer,
      AppRoutes.gcodeViewer,
      AppRoutes.documentViewer,
      AppRoutes.workbookViewer,
      AppRoutes.presentationViewer,
    },
    {AppId.files},
  ),
  ({AppRoutes.photos}, {AppId.photos}),
  ({AppRoutes.music}, {AppId.music}),
  ({AppRoutes.videos}, {AppId.videos}),
  ({AppRoutes.calendar}, {AppId.calendar}),
  ({AppRoutes.docs}, {AppId.docs}),
  ({AppRoutes.sheets}, {AppId.sheets}),
  ({AppRoutes.slides}, {AppId.slides}),
  ({AppRoutes.books}, {AppId.books}),
  // Books reaches the books and audiobooks Books lists without Files (#4121, #4932).
  ({AppRoutes.bookReader, AppRoutes.audiobook}, {AppId.files, AppId.books}),
  ({AppRoutes.chat}, {AppId.chat}),
  ({AppRoutes.vault}, {AppId.vault}),
  ({AppRoutes.feeds}, {AppId.feeds}),
];

/// Returns the landing route for [apps]: [landingApp] when non-empty and in
/// [apps], otherwise the first granted app in canonical drawer order, falling
/// back to [AppRoutes.settings] when none is granted (#4114, #4120).
String landingRouteFor(Iterable<String> apps, {String? landingApp}) {
  final granted = apps is Set<String> ? apps : apps.toSet();
  if (landingApp != null &&
      landingApp.isNotEmpty &&
      granted.contains(landingApp)) {
    for (final (app, route) in _landingOrder) {
      if (app == landingApp) return route;
    }
  }
  for (final (app, route) in _landingOrder) {
    if (granted.contains(app)) return route;
  }
  return AppRoutes.settings;
}

/// Returns the grantable apps of which at least one must be held to open
/// [location], or null when any signed-in account may open it (#4114).
Set<String>? requiredAppsForRoute(String location) {
  final path = Uri.tryParse(location)?.path ?? location;
  const slidesPrefix = '${AppRoutes.slides}/';
  const presentSuffix = '/present';
  if (path.startsWith(slidesPrefix) && path.endsWith(presentSuffix)) {
    final target = path.substring(
      slidesPrefix.length,
      path.length - presentSuffix.length,
    );
    if (opensInPresentationViewer(target)) {
      return const {AppId.files, AppId.slides};
    }
  }
  for (final (prefixes, apps) in _routeAppRules) {
    if (_isUnderAny(prefixes, path)) return apps;
  }
  const viewPrefix = '${AppRoutes.viewFile}/';
  if (path.startsWith(viewPrefix)) {
    final target = path.substring(viewPrefix.length);
    return switch (fileKindForName(target)) {
      FileKind.pdf ||
      FileKind.epub ||
      FileKind.cbz => const {AppId.files, AppId.books},
      FileKind.video => const {AppId.files, AppId.photos, AppId.videos},
      FileKind.image || FileKind.svg => const {AppId.files, AppId.photos},
      FileKind.qdoc => const {AppId.files, AppId.docs},
      FileKind.qsheet => const {AppId.files, AppId.sheets},
      FileKind.qslide => const {AppId.files, AppId.slides},
      _ => const {AppId.files},
    };
  }
  return null;
}

/// The landing route [destinationAfterSignIn] picked optimistically because
/// [AppSettings.apps] had not loaded yet, so the follow-up redirect once grants
/// and the account's chosen opening app arrive stays silent (#4114, #4120).
String? _awaitingInitialLandingRoute;

/// Resets internal redirect state between tests.
@visibleForTesting
void resetRouterLandingState() => _awaitingInitialLandingRoute = null;

bool _matchesInitialLanding(String waitingRoute, String location) {
  final path = Uri.tryParse(location)?.path ?? location;
  if (path == waitingRoute) return true;
  if (waitingRoute == AppRoutes.chat) {
    return path == AppRoutes.chatChannel(ChatController.defaultChannelSlug);
  }
  if (waitingRoute == AppRoutes.calendar) {
    return CalendarView.values.any(
      (view) => path == '${AppRoutes.calendar}/${view.slug}',
    );
  }
  return false;
}

void _showRedirectSnackBar(BuildContext context, String message) {
  final messenger = context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
  if (messenger == null) return;
  // A synchronous redirect runs during frame 1 before GoRouter builds the
  // target page's Scaffold; deferring past a microtask attaches the
  // post-frame callback to the frame that mounts the destination (#4114).
  unawaited(
    Future<void>.microtask(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!messenger.mounted) return;
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      });
    }),
  );
}

/// Whether [location] is one of [routes] or a path under one: `/admin/x`
/// is under `/admin`, `/admin-old` is not. An exact match let a page's tab
/// URLs past the gate the page itself was behind (#2349).
bool _isUnderAny(Set<String> routes, String location) =>
    routes.any((route) => location == route || location.startsWith('$route/'));

/// Fetches `/auth/status` for routing checks, returning null when the Quark
/// cannot answer.
Future<AuthStatus?> _probeAccountStatus() async {
  try {
    return await authStatusProbe();
  } catch (_) {
    return null;
  }
}

/// Top-level redirect — handles auth gating.
/// The app's auth/terms gate. Exported so tests can drive the real rules
/// without mounting every page in the app.
@visibleForTesting
Future<String?> authRedirect(BuildContext context, GoRouterState state) async {
  final location = state.matchedLocation;

  // The terms and privacy pages are always reachable, even before connecting a
  // Quark, accepting terms, or signing in.
  if (location == AppRoutes.terms || location == AppRoutes.privacy) return null;

  // A link to a real Quark ends the demo, which could not reach it (#5668).
  if (AppSettings.instance.demoMode.value &&
      const {
        AppRoutes.addQuark,
        AppRoutes.invite,
        AppRoutes.connect,
      }.contains(location)) {
    await AppSettings.instance.setDemoMode(false);
    if (!context.mounted) return null;
  }

  // A connect QR code (#2345) or family-member invitation (#4450) saves a
  // Quark and signs in, so it needs neither, and its one-time code must not be
  // copied into a `from` parameter. The page moves on through this gate once
  // it is done.
  if (location == AppRoutes.addQuark || location == AppRoutes.invite) {
    return null;
  }

  // A pairing link (<home address>/connect?id=<Quark ID>, #3217, #4873)
  // verifies the Quark's identity and pins it before terms or sign-in.
  if (location == AppRoutes.connect &&
      state.uri.queryParameters.containsKey('id')) {
    return null;
  }

  // Routes reachable without a session.
  //
  // /login is deliberately not in here (#1827). It used to be, and returning
  // null for it meant the setup-vs-login decision only ever ran for a
  // signed-out user landing on a *protected* route — so picking an unclaimed
  // Quark from the login page left the user on a sign-in form that could only
  // answer "invalid credentials". Falling through to the probe below is what
  // sends them to /setup instead; activeHostNotifier is in
  // routerRefreshListenable, so switching hosts re-runs this.
  const publicRoutes = {
    AppRoutes.setup,
    AppRoutes.recover,
    AppRoutes.forgotPassword,
    AppRoutes.requestAccount,
  };

  // Where the visitor was headed, carried through every gate in turn — add a
  // Quark, terms, sign-in — so the last one lands there rather than on Files
  // (#2500, #3257). On /login it is the one login already carries.
  final headedFor = location == AppRoutes.login
      ? state.uri.queryParameters[AppRoutes.loginFromParam]
      : _isUnderAny(publicRoutes, location)
      ? null
      : state.uri.toString();

  // No Quark configured at all. /setup and /recover are useless too — there is
  // no API base to talk to — so everything lands on login, which is where
  // hosts are added (#1639).
  if (AppSettings.instance.activeHost == null) {
    return location == AppRoutes.login ? null : AppRoutes.loginFrom(headedFor);
  }

  // Terms must be accepted for this Quark before anything else, including the
  // public routes below: with login as the landing page, connecting a Quark
  // from the login page still has to show terms straight away (#1631).
  if (!AppSettings.instance.hasAcceptedTerms.value) {
    return AppRoutes.termsFrom(headedFor);
  }

  // A stored session is honored on launch instead of asking for credentials
  // again (#1645). This sits above the public-route allowance below, which
  // returns null for /login and would otherwise leave a token-holding user
  // parked on the landing page (#1639).
  //
  // Optimistic: no probe first. A stale token self-heals — checkUnauthorized
  // clears it on any 401, sessionTokenNotifier is in routerRefreshListenable,
  // and the gate re-runs and lands the user back on login.
  if (location == AppRoutes.login &&
      AppSettings.instance.sessionToken != null) {
    return destinationAfterSignIn(
      state.uri.queryParameters[AppRoutes.loginFromParam],
    );
  }

  if (_isUnderAny(publicRoutes, location)) return null;

  // Admin-only pages (#1928). [AppSettings.isAdmin] is not persisted and
  // starts false on every launch, so trusting it would bounce an admin who
  // opens one of these from a link; the Quark is asked instead. A failed call
  // counts as no: the page could only render refusals.
  if (AppSettings.instance.sessionToken != null &&
      _isUnderAny(adminRoutes, location)) {
    final status = await _probeAccountStatus();
    if (status != null && status.isAdmin) return null;
    // Said, not just done: someone following an admin's link otherwise
    // lands on their landing page with no idea why (#2477, #4114). Shown after
    // the frame builds: on a cold deep link there is no Scaffold until then.
    _awaitingInitialLandingRoute = null;
    if (context.mounted) _showRedirectSnackBar(context, Errors.adminOnly);
    return landingRouteFor(
      status?.apps ?? AppSettings.instance.effectiveApps,
      landingApp: status != null && status.landingAppProvided
          ? status.landingApp
          : AppSettings.instance.landingApp.value,
    );
  }

  // Initial silent bounce once grants and the chosen opening app arrive (#4114,
  // #4120). Runs even if the optimistic route (like /files) is also granted.
  final waitingRoute = _awaitingInitialLandingRoute;
  if (AppSettings.instance.sessionToken != null && waitingRoute != null) {
    if (!_matchesInitialLanding(waitingRoute, location)) {
      _awaitingInitialLandingRoute = null;
    } else if (AppSettings.instance.apps.value != null) {
      _awaitingInitialLandingRoute = null;
      final settings = AppSettings.instance;
      final target = landingRouteFor(
        settings.effectiveApps,
        landingApp: settings.landingApp.value,
      );
      if (!_matchesInitialLanding(target, location)) {
        if (target != AppRoutes.files &&
            settings.filesWelcome.value == FilesWelcome.signedIn) {
          unawaited(settings.dismissFilesWelcome());
        }
        return target;
      }
    }
  }

  // App-grant gate (#4114): once the session's grants have loaded, refuse
  // apps the account cannot open and move to their landing page.
  final requiredApps = requiredAppsForRoute(location);
  if (AppSettings.instance.sessionToken != null && requiredApps != null) {
    if (AppSettings.instance.apps.value != null &&
        !AppSettings.instance.hasAnyApp(requiredApps)) {
      _showRedirectSnackBar(context, Errors.appNotGranted);
      return landingRouteFor(
        AppSettings.instance.effectiveApps,
        landingApp: AppSettings.instance.landingApp.value,
      );
    }
  }

  // Already authenticated. The first sign-in on a phone is offered backup on
  // the way to wherever it was headed (#5571).
  if (AppSettings.instance.sessionToken != null) {
    return PhoneBackupOfferController.instance.isOfferDue.value &&
            location != AppRoutes.phoneBackupOffer
        ? AppRoutes.phoneBackupOfferFrom(state.uri.toString())
        : null;
  }

  _awaitingInitialLandingRoute = null;
  final destination = await destinationForSignedOutUser();
  // /login is public, so "stay put" is a real answer here — returning the
  // location we are already at would be a redirect loop.
  if (destination == location) return null;
  // The link they followed rides along, so signing in returns to it (#2500).
  return destination == AppRoutes.login
      ? AppRoutes.loginFrom(headedFor)
      : destination;
}

/// Where signing in lands: [from], the location a signed-out visitor asked
/// for, when it is a path inside the app (#2500), and the account's landing
/// route otherwise (#4114). Another site, a `//host` link or the login page
/// itself all mean the landing route, so a crafted link can't send a fresh
/// sign-in anywhere else.
String destinationAfterSignIn(
  String? from, {
  Iterable<String>? apps,
  String? landingApp,
}) {
  final location = _inAppLocation(from);
  if (location == null ||
      _isUnderAny({AppRoutes.login}, Uri.parse(location).path)) {
    final settings = AppSettings.instance;
    final target = landingRouteFor(
      apps ?? settings.effectiveApps,
      landingApp: landingApp ?? settings.landingApp.value,
    );
    _awaitingInitialLandingRoute = (apps == null && settings.apps.value == null)
        ? target
        : null;
    if (target != AppRoutes.files &&
        settings.filesWelcome.value == FilesWelcome.signedIn) {
      unawaited(settings.dismissFilesWelcome());
    }
    return target;
  }
  _awaitingInitialLandingRoute = null;
  return location;
}

/// [location] when it is a path inside the app, and null otherwise. It comes
/// out of a URL anyone can write, so another site and a `//host` link are
/// both refused.
String? _inAppLocation(String? location) {
  final uri = Uri.tryParse(location ?? '');
  return uri == null ||
          uri.hasScheme ||
          uri.hasAuthority ||
          !uri.path.startsWith('/')
      ? null
      : uri.toString();
}

/// Where a user who has accepted terms but holds no session belongs:
/// [AppRoutes.setup] on a Quark nobody has claimed yet, [AppRoutes.login]
/// otherwise.
///
/// An unreachable Quark also resolves to [AppRoutes.login]. This used to
/// resolve to "stay where you are", which stranded a signed-out user on a
/// /files that could only render errors — including the user who had just
/// accepted terms, if the status call happened to fail at that moment (#1624).
/// Login is the screen they need either way, and it surfaces the connection
/// failure when they try to sign in.
///
/// A user already sitting on /login therefore stays there when the probe
/// fails, which is why the sign-in form carries a manual "set up this Quark"
/// link as well — a failed or slow probe must never be the only way to reach
/// /setup (#1827).
Future<String> destinationForSignedOutUser() async {
  try {
    final status = await authStatusProbe();
    return status.setupComplete ? AppRoutes.login : AppRoutes.setup;
  } catch (_) {
    return AppRoutes.login;
  }
}

/// Where to land once terms have just been accepted, on the way to [from],
/// the location the terms gate interrupted (#3257).
///
/// The terms page navigates here directly rather than bouncing through /files
/// and trusting [authRedirect] to move the user on: that second hop silently
/// did nothing whenever the status call failed (#1624).
Future<String> destinationAfterAcceptingTerms([String? from]) async {
  final settings = AppSettings.instance;
  // No Quark configured is a login-page state now, not a file-browser one:
  // that is where hosts are added (#1639).
  if (settings.activeHost == null) return AppRoutes.loginFrom(from);
  if (settings.sessionToken != null) return destinationAfterSignIn(from);
  final destination = await destinationForSignedOutUser();
  return destination == AppRoutes.login
      ? AppRoutes.loginFrom(from)
      : destination;
}
