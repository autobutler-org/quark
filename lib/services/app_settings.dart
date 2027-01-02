import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:quark/controllers/chat_reminders_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/file_browser_cache.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/models/feature_flag.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/pdf_view_settings.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/book_offline_store.dart';
import 'package:quark/services/chat_collapsed_areas_store.dart';
import 'package:quark/services/demo_quark.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:quark/services/local_trust.dart';
import 'package:quark/services/photo_disk_cache.dart';
import 'package:quark/services/reading_place_store.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_quicktype.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/chat_outbox_storage.dart';
import 'package:quark/utils/chat_read_cache_storage.dart';
import 'package:quark/utils/chat_search_storage.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/emulator_loopback.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/pdf_margin_trim.dart';
import 'package:quark/utils/photo_disk_cache_config.dart';
import 'package:quark/utils/read_aloud_config.dart';
import 'package:quark/utils/session_cookie.dart';
import 'package:quark/utils/session_key_cache.dart';
import 'package:quark/utils/sign_in_storage.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show
        AlbumSort,
        EqualizerSettings,
        PhotoMapTileSource,
        QuarkThemeColor,
        ReplayGainMode;
import 'package:shared_preferences/shared_preferences.dart';

/// Stable ids for every grantable drawer app in canonical priority order
/// (#4113, #4114). Feeds comes last so an account without a chosen opening app
/// keeps opening where it did before Feeds was grantable (#5325).
abstract final class AppId {
  static const files = 'files';
  static const photos = 'photos';
  static const music = 'music';
  static const videos = 'videos';
  static const calendar = 'calendar';
  static const docs = 'docs';
  static const sheets = 'sheets';
  static const slides = 'slides';
  static const books = 'books';
  static const chat = 'chat';
  static const vault = 'vault';
  static const feeds = 'feeds';

  static const List<String> all = [
    files,
    photos,
    music,
    videos,
    calendar,
    docs,
    sheets,
    slides,
    books,
    chat,
    vault,
    feeds,
  ];
}

/// Matches an explicit URI scheme prefix (`https://`, `http://`, `ws://`, ...).
///
/// Requires the `://` so a schemeless `host:port` is not mistaken for a scheme
/// — `Uri.parse('quark.local:8080')` reads `quark.local` as the scheme, which
/// is exactly the misparse this normalization exists to prevent.
final _schemePrefix = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*://');

/// Ensures a host address carries an explicit scheme, defaulting to `https://`.
///
/// A quark serves TLS, so a bare hostname must resolve to `https://` — without
/// a scheme `Uri.parse` yields a path-only URI with no authority and the
/// request silently degrades to plain HTTP against port 80.
///
/// An address that already names a scheme is returned untouched: an explicit
/// `http://` the user typed stays `http://`. Empty and origin-relative
/// addresses (the web build stores `/`) are left alone — they have no host.
String normalizeHostAddress(String address) {
  final trimmed = address.trim();
  if (trimmed.isEmpty || trimmed.startsWith('/')) return trimmed;
  if (_schemePrefix.hasMatch(trimmed)) return trimmed;
  return 'https://$trimmed';
}

/// Base URL used when no host has been configured yet.
///
/// Matches the plain-HTTP dev target (`make serve/backend`), which serves
/// :8080 in insecure mode. Only ever reached when [AppSettings.activeHost] is
/// null — a configured host always wins.
const String defaultApiBaseUrl = 'http://localhost:8080';

/// The address requests to the active Quark go to right now, or null with no
/// Quark configured.
///
/// Its remote-access address while [ConnectionController] has switched to it
/// (#1880), and [AppSettings.activeHost] otherwise. Anything that builds a URL
/// for the active Quark reads this rather than [AppSettings.activeHost], which
/// stays the Quark's identity: the key its session and terms are stored under.
String? get activeBaseUrl =>
    ConnectionController.instance.baseUrl ?? AppSettings.instance.activeHost;

/// [activeBaseUrl], falling back to [defaultApiBaseUrl].
///
/// `API_BASE_URL` overrides the fallback at build time via
/// `--dart-define=API_BASE_URL=...`.
String get apiBaseUrl =>
    activeBaseUrl ??
    const String.fromEnvironment(
      'API_BASE_URL',
      defaultValue: defaultApiBaseUrl,
    );

/// The Quark and account in use: [apiBaseUrl] and the signed-in username. A
/// cache keyed by it forgets what another Quark or account left.
String get accountScope =>
    '$apiBaseUrl\u0000${AppSettings.instance.username ?? ''}';

/// [accountScope] keyed by the Quark's identity, [AppSettings.activeHost],
/// rather than [apiBaseUrl], which moves to the remote-access address
/// whenever [ConnectionController] switches. A cache keyed by it keeps what
/// it holds across that switch, which on a launch away from home is what
/// lets a listing kept on disk (#1781) survive until the page reads it.
String get quarkAccountScope =>
    '${AppSettings.instance.activeHost ?? apiBaseUrl}'
    '\u0000${AppSettings.instance.username ?? ''}';

/// [quarkAccountScope] while someone is signed in, and null otherwise: what a
/// listing snapshot on disk is kept for (#1781). Nothing is written with
/// nobody signed in, and a snapshot read under another scope is deleted.
String? get snapshotScope =>
    AppSettings.instance.sessionToken == null ? null : quarkAccountScope;

/// [apiBaseUrl] as a [Uri], with the Android emulator's loopback alias applied.
///
/// The emulator reaches the host machine at 10.0.2.2 rather than localhost, so
/// a loopback address is rewritten before any request goes out.
Uri get apiBaseUri {
  final uri = Uri.parse(apiBaseUrl);
  if (!kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      isLoopbackHost(uri.host)) {
    return uri.replace(host: emulatorHostAlias);
  }
  return uri;
}

/// [path] on the Quark as a complete address. In a web build served by the
/// Quark, [apiBaseUri] has no host, so it is resolved against [page] (the
/// page's own address, [Uri.base] by default). A request doesn't need this,
/// because the browser completes it. Anything else does: a socket, or a link
/// someone copies.
Uri absoluteApiUri(String path, {Uri? base, Uri? page}) {
  final uri = (base ?? apiBaseUri).resolve(path);
  return uri.hasAuthority ? uri : (page ?? Uri.base).resolveUri(uri);
}

/// Whether the browser holds the session for the Quark at a host address in
/// the Quark's HttpOnly `session` cookie, so the app must not hold or persist
/// the token itself (#2156): the web build talking to the origin that served
/// it. Everywhere else the app keeps the token and sends it as a Bearer.
/// Overridable in tests, where `kIsWeb` is always false.
@visibleForTesting
bool Function(String hostAddress) usesCookieSession = _usesCookieSession;

bool _usesCookieSession(String hostAddress) =>
    kIsWeb && isSameOrigin(hostAddress, Uri.base);

/// A saved Quark: its name, the address it answers on at home, and the
/// remote-access address it reported, if any.
class HostEntry {
  final String name;
  final String hostAddress;

  /// Where the Quark answers through remote access, learned from
  /// `GET /settings/remote-access` while on [hostAddress] (#1880). Null until
  /// then, and again once remote access is turned off.
  ///
  /// Left out of [toJson] while null, so an entry without one saves exactly as
  /// entries did before the field existed, and those load with it null.
  final String? remoteAddress;

  /// Whether the Quark is on a network the household runs itself, learned
  /// like [remoteAddress] (#5660). This device then reaches [remoteAddress]
  /// over its own network connection, such as a VPN app the user already has,
  /// and never through the node inside the app. Left out of [toJson] while
  /// false.
  final bool ownTailnet;

  /// The Headscale household the Quark enrolled into, learned like
  /// [remoteAddress] (#4543). Unlike it, it is kept when remote access is
  /// turned off or the Quark is unreachable, since that is when support needs
  /// it, and only a new non-empty value replaces it. Left out of [toJson]
  /// while null.
  final String? household;

  /// The Quark's node name on the tailnet, kept like [household].
  final String? nodeName;

  /// The Quark's pinned Ed25519 server identity public key in standard base64
  /// (#4873). Pinned at pairing or on first verified `/identity` response, and
  /// left out of [toJson] while null.
  final String? identityPublicKey;

  HostEntry({
    required this.name,
    required this.hostAddress,
    this.remoteAddress,
    this.ownTailnet = false,
    this.household,
    this.nodeName,
    this.identityPublicKey,
  });

  /// Whether a support ID has been learned for this Quark.
  bool get hasSupportInfo => household != null || nodeName != null;

  /// The short Quark ID (`XXXX-XXXX-XXXX-XXXX`) derived from
  /// [identityPublicKey], or null when this Quark is not pinned.
  String? get quarkId => quarkIdFromPublicKeyBase64(identityPublicKey);

  Map<String, String> toJson() => {
    'name': name,
    'hostAddress': hostAddress,
    'remoteAddress': ?remoteAddress,
    if (ownTailnet) 'ownTailnet': 'true',
    'household': ?household,
    'nodeName': ?nodeName,
    'identityPublicKey': ?identityPublicKey,
  };

  static HostEntry fromJson(Map<String, dynamic> m) {
    final rawKey = _nonEmpty(m['identityPublicKey']);
    return HostEntry(
      name: m['name'] ?? '',
      hostAddress: m['hostAddress'] ?? '',
      remoteAddress: _nonEmpty(m['remoteAddress']),
      ownTailnet: m['ownTailnet'] == 'true',
      household: _nonEmpty(m['household']),
      nodeName: _nonEmpty(m['nodeName']),
      identityPublicKey: decodeIdentityPublicKey(rawKey) == null
          ? null
          : rawKey,
    );
  }

  static String? _nonEmpty(Object? value) =>
      value is String && value.isNotEmpty ? value : null;
}

/// The app's saved state: the known Quarks and which one is active, each one's session token and username, the
/// theme, demo mode, and accepted terms. Tokens go to secure storage, except on web.
/// What the Files landing greets the user with (#2022).
enum FilesWelcome {
  /// Nothing: a stored session, a reload, or a greeting already dismissed.
  none,

  /// A one-line "welcome back", after an explicit sign-in.
  signedIn,

  /// The start-here card for an owner who has just finished setup.
  newOwner,
}

class AppSettings {
  AppSettings._();
  static final AppSettings instance = AppSettings._();

  /// Light, dark or system. Follows the account across devices (#1914): the
  /// value shown is the one last kept for the current Quark and account.
  final ValueNotifier<ThemeMode> themeMode = ValueNotifier(ThemeMode.system);

  /// Auto-refresh interval in seconds, 0 for disabled. Follows the account
  /// like [themeMode]. Change it with [setRefreshIntervalSeconds].
  final ValueNotifier<int> refreshInterval = ValueNotifier(15);

  /// Whether the document editor saves on its own a moment after each edit.
  /// On by default. Follows the account like [themeMode].
  final ValueNotifier<bool> documentAutoSave = ValueNotifier(true);

  /// Whether the document editor draws its page dark (#938). Off by default.
  /// Follows the account like [themeMode].
  final ValueNotifier<bool> documentDarkPage = ValueNotifier(false);

  /// What downloading a HEIC photo saves (#4188): the original by default.
  /// Follows the account like [themeMode]. Change it with
  /// [setPhotoDownloadFormat].
  final ValueNotifier<PhotoDownloadFormat> photoDownloadFormat = ValueNotifier(
    PhotoDownloadFormat.original,
  );

  /// Whether a photo downloaded from this account loses its location
  /// (#4177): on by default. Follows the account like [themeMode]. Change it
  /// with [setRemoveDownloadLocation].
  final ValueNotifier<bool> removeDownloadLocation = ValueNotifier(
    DownloadStrip.defaults.location,
  );

  /// Whether a downloaded photo also loses its camera details (#4177): off by
  /// default. Follows the account like [themeMode]. Change it with
  /// [setRemoveDownloadCamera].
  final ValueNotifier<bool> removeDownloadCamera = ValueNotifier(
    DownloadStrip.defaults.camera,
  );

  /// What a download removes, as [removeDownloadLocation] and
  /// [removeDownloadCamera] stand now.
  DownloadStrip get downloadStrip => DownloadStrip(
    location: removeDownloadLocation.value,
    camera: removeDownloadCamera.value,
  );

  /// The personal preferences last used on each Quark by each account, keyed
  /// by [_hostKey] and then username, each slot keyed like the device-wide
  /// prefs. Restored by [_restorePersonalSettings] (#1914).
  Map<String, Map<String, Map<String, Object>>> _personalSettings = {};

  /// Whether the user asked for the high-contrast themes in Settings (#2601),
  /// for a platform with no contrast setting of its own, such as the web.
  /// Off still honors the platform's setting.
  final ValueNotifier<bool> highContrast = ValueNotifier(false);

  /// Whether the navigation controls are mirrored for the left hand (#1812):
  /// the brand button and the drawer on the right, floating buttons on the
  /// left.
  final ValueNotifier<bool> leftHanded = ValueNotifier(false);

  /// How music on this device evens out loudness between songs (#4765), set
  /// with [setReplayGainMode]. Off until chosen.
  final ValueNotifier<ReplayGainMode> replayGainMode = ValueNotifier(
    ReplayGainMode.off,
  );

  /// The music equalizer (#4766), set with [setMusicEqualizer]. Kept per
  /// Quark and account on this device and never uploaded, so one account's
  /// equalizer is not another's; off for an account that never set it, and
  /// while signed out.
  final ValueNotifier<EqualizerSettings> musicEqualizer = ValueNotifier(
    EqualizerSettings.off,
  );

  /// How fast long audio, an audiobook or a long recording, plays on this
  /// device (#4931), 0.5 to 3, set with [setLongAudioSpeed]. Music plays at
  /// its own speed whatever this is.
  final ValueNotifier<double> longAudioSpeed = ValueNotifier(1.0);

  /// How loud the music player plays on this device (#6087), 0 to 1, set
  /// with [setMusicVolume]. It scales the ReplayGain-leveled volume, and
  /// stays on the device rather than going to the Quark.
  final ValueNotifier<double> musicVolume = ValueNotifier(1.0);

  /// How fast Read Aloud speaks books on this device (#4912), 0.5 to 3, set
  /// with [setReadAloudSpeed]. Kept separate from [longAudioSpeed] so speech
  /// pace never alters human-narrated audiobooks.
  final ValueNotifier<double> readAloudSpeed = ValueNotifier(
    ReadAloudConfig.defaultSpeed,
  );

  /// How fast chat's voice messages play on this device (#5838), one of
  /// [chatVoiceSpeeds], set with [setChatVoiceSpeed].
  final ValueNotifier<double> chatVoiceSpeed = ValueNotifier(1.0);

  /// The speeds voice messages offer, slowest first.
  static const chatVoiceSpeeds = [1.0, 1.5, 2.0];

  /// How many bytes of photo previews this device keeps on disk (#4221),
  /// picked in Settings from `PhotoDiskCacheConfig.previewBudgetChoices`.
  final ValueNotifier<int> photoPreviewCacheBytes = ValueNotifier(
    PhotoDiskCacheConfig.defaultPreviewBudgetBytes,
  );

  /// Whether Photos shows its Locations view and the viewer's map preview
  /// (#3557). Off hides both, and no map tile is fetched at all.
  ///
  /// This and the two below are the photo map the account gets, its own
  /// choices with the Quark's defaults applied (#4277): the Quark resolves
  /// them, `SettingsService.refreshPhotoMap` fetches them, and [applyPhotoMap]
  /// keeps them per Quark and account for the first frame. Unlike the other
  /// personal preferences, nothing here is ever uploaded as the account's
  /// choice, so an account that never chose keeps following the admin.
  final ValueNotifier<bool> photoMapEnabled = ValueNotifier(true);

  /// Where the photo map draws its tiles from (#3557): the Quark's own pack
  /// unless the account chose otherwise and the Quark allows it.
  final ValueNotifier<PhotoMapTileSource> photoMapTiles = ValueNotifier(
    PhotoMapTileSource.quark,
  );

  /// The `{z}/{x}/{y}` URL template of the household's own tile server, used
  /// when [photoMapTiles] is [PhotoMapTileSource.custom].
  final ValueNotifier<String> photoMapCustomTileUrl = ValueNotifier('');

  /// The view a bare `/calendar` opens on, on this device (#2521), or null
  /// until the user picks one in Settings: then `CalendarView.opening` picks
  /// List on a phone and Week otherwise (#4231). A link naming a view still
  /// wins.
  final ValueNotifier<CalendarView?> defaultCalendarView = ValueNotifier(null);

  /// Whether the app shows its bundled samples instead of a Quark (#5668).
  ///
  /// While it is on, [activeHostEntry], [sessionToken] and [username] are the
  /// demo Quark's (`demo_quark.dart`). The saved Quarks, their sessions and
  /// stored preferences are neither read for the demo account nor changed, and
  /// prior in-memory settings return when it is turned off.
  final ValueNotifier<bool> demoMode = ValueNotifier(false);

  _DemoSettingsSnapshot? _preDemoSnapshot;
  final Map<String, Object?> _demoPrefs = {};

  static final HostEntry _demoHost = HostEntry(
    name: demoHostName,
    hostAddress: demoHostAddress,
  );

  /// How the photo grid orders its items, and the direction — All photos,
  /// every category tab, and every album view (#2509). Newest taken first
  /// until the user picks otherwise (#2592).
  final ValueNotifier<PhotoSortField> photoSortField = ValueNotifier(
    PhotoSortField.taken,
  );
  final ValueNotifier<PhotoSortOrder> photoSortOrder = ValueNotifier(
    PhotoSortOrder.desc,
  );

  /// The albums shown in their custom order (#4194), each as its Quark, its
  /// account and its id joined by tabs, since album ids are only unique on
  /// one Quark. The order itself is on the Quark; the choice to show it is
  /// this device's, like the sort.
  final ValueNotifier<Set<String>> customOrderAlbums = ValueNotifier(const {});

  /// Whether the photo grid folds a burst or a RAW+JPEG pair into one tile
  /// (#4184). On until the user turns it off from the sort menu.
  final ValueNotifier<bool> stackPhotos = ValueNotifier(true);

  /// The stacks the user unstacked, by stack id, which the grid shows as
  /// separate photos however [stackPhotos] is set (#4184).
  final ValueNotifier<Set<String>> unstackedPhotoStacks = ValueNotifier(
    const {},
  );

  /// The photo each stack shows on its tile, by stack id, where the user
  /// chose one other than the first (#4184).
  final ValueNotifier<Map<String, String>> photoStackPicks = ValueNotifier(
    const {},
  );

  /// How the Photos sidebar orders the user's albums (#2510).
  final ValueNotifier<AlbumSort> albumSort = ValueNotifier(AlbumSort.nameAsc);

  /// The columns the Files list shows until the user picks otherwise.
  static const Set<FileListColumn> defaultFileListColumns = {
    FileListColumn.modified,
    FileListColumn.size,
  };

  /// The columns the Files list shows beside Name (#1565, #1566). Kept on
  /// this device, not on the Quark.
  final ValueNotifier<Set<FileListColumn>> fileListColumns = ValueNotifier(
    defaultFileListColumns,
  );

  /// Whether the "More apps" section in the navigation drawer is expanded on
  /// this device (#4662). Kept locally as a display preference, not synced to
  /// the account.
  final ValueNotifier<bool> drawerMoreAppsExpanded = ValueNotifier(false);

  /// The layout chosen in Files (list, grid, or wide-screen tree split view,
  /// #3242). Kept on this device; narrow screens ignore `tree` at render time.
  final ValueNotifier<FileBrowserViewMode> fileBrowserViewMode = ValueNotifier(
    FileBrowserViewMode.list,
  );

  /// The order the signed-in account gave the drawer's apps, by
  /// `QuarkDrawerSection` name (#5264). Empty keeps the app's own order.
  /// Cached per Quark and account, never device-wide, and kept current from
  /// `/settings/me`. Pinned apps keep their own order in [pinnedApps].
  final ValueNotifier<List<String>> drawerOrder = ValueNotifier(const []);

  /// Sets [drawerOrder] in memory and caches it per Quark and account.
  Future<void> setDrawerOrder(Iterable<String> names) async {
    final next = List<String>.unmodifiable(names);
    if (!listEquals(drawerOrder.value, next)) drawerOrder.value = next;
    if (demoMode.value) return;
    await _savePersonalSetting(_drawerOrderKey, next);
  }

  List<HostEntry> _hosts = [];
  int _activeIndex = -1;

  /// Session tokens per Quark, keyed by [_hostKey].
  ///
  /// Per-host, not app-wide: a single token meant switching Quarks carried the
  /// old one along, so the router's gate believed you were signed in to a
  /// Quark you had never logged into. Against a reachable Quark that resolved
  /// itself — a 401 clears the token — but an unreachable one never answers at
  /// all, so the stale token stood and every page failed instead (#1645).
  Map<String, String> _sessionTokens = {};

  /// The username signed in on each Quark, keyed by [_hostKey].
  ///
  /// Not a secret, so it sits in plain preferences rather than secure storage
  /// alongside the token. Recorded so the account-deletion confirmation can
  /// name the account it is about to delete and check what the user typed
  /// before the request goes out (#1762).
  Map<String, String> _usernames = {};

  /// Accounts this device has already seen use keyed auth or keyed recovery
  /// on each Quark, keyed by [_hostKey] and then username (#2784).
  ///
  /// Trust on first use: survives sign-out so a compromised Quark cannot
  /// claim `legacy` or `legacyRecovery` on a subsequent login or recovery
  /// and harvest the raw password or phrase unprompted.
  Map<String, Map<String, ({bool auth, bool recovery})>> _keyedAccounts = {};
  SharedPreferences? _prefs;

  /// The loaded [SharedPreferences] instance once [load] has completed, or
  /// null in unit and widget tests that do not load preferences.
  SharedPreferences? get loadedPrefs => _prefs;

  /// Notifies listeners whenever the session token changes.
  /// The router listens to this to redirect to login when a 401 clears the token.
  final ValueNotifier<String?> sessionTokenNotifier = ValueNotifier(null);

  /// Whether the user signed in on the current [activeHost] is an admin.
  ///
  /// Kept current by [AuthService.watchAccount] from `GET /auth/status`. It
  /// only decides what the app shows (the Quark enforces admin-only routes
  /// itself), so it is not persisted: every launch asks again. A failed
  /// start-up ask is retried when the events socket first opens (#3465).
  final ValueNotifier<bool> isAdmin = ValueNotifier(false);

  /// Grantable app ids the signed-in account can open on the current
  /// [activeHost], kept current by [AuthService.watchAccount] (#4114). Null
  /// until loaded for the active session.
  final ValueNotifier<Set<String>?> apps = ValueNotifier(null);

  static final Set<String> _allAppsSet = Set<String>.unmodifiable(AppId.all);

  /// The effective granted app ids, defaulting to every grantable app while
  /// [apps] is null.
  Set<String> get effectiveApps => apps.value ?? _allAppsSet;

  /// The app ids the current [activeHost] can grant, pin and open on. An older
  /// Quark knows fewer than [AppId.all] and refuses the rest (#5325).
  Set<String> get grantableApps => _grantableApps;
  Set<String> _grantableApps = _allAppsSet;

  /// The apps the signed-in account can pin or choose to open on: the granted
  /// ones among [grantableApps].
  Set<String> get selectableApps => effectiveApps.intersection(grantableApps);

  /// Updates [apps] and [grantableApps] (every app when omitted), notifying
  /// listeners of [apps] only when the loaded set changed.
  void setApps(Iterable<String> granted, {Set<String>? grantable}) {
    _grantableApps = grantable ?? _allAppsSet;
    final next = Set<String>.unmodifiable(granted);
    final current = apps.value;
    if (current != null && setEquals(current, next)) return;
    apps.value = next;
  }

  /// Clears loaded [apps] back to the pre-load default.
  void clearApps() {
    _grantableApps = _allAppsSet;
    if (apps.value != null) apps.value = null;
  }

  /// Grantable app id the signed-in account chose to open on (#4120), or null
  /// for automatic selection. Cached per Quark and account in personal
  /// settings (never device-wide) and kept current from `GET /auth/status` and
  /// `PUT /users/me/landing-app`.
  final ValueNotifier<String?> landingApp = ValueNotifier(null);

  /// Updates [landingApp] in memory and caches it per Quark and account.
  ///
  /// Empty strings normalize to null (automatic). Does nothing to persistent
  /// storage when there is no active host or username.
  Future<void> setLandingApp(String? appId) async {
    final next = appId != null && appId.isNotEmpty ? appId : null;
    if (landingApp.value != next) landingApp.value = next;
    if (demoMode.value) return;
    final host = activeHost;
    final user = username;
    if (host == null || user == null) return;
    final hostKey = _hostKey(host);
    final slot = (_personalSettings[hostKey] ??= {})[user] ??= {};
    if (next == null) {
      if (!slot.containsKey(_landingAppKey)) return;
      slot.remove(_landingAppKey);
    } else {
      if (slot[_landingAppKey] == next) return;
      slot[_landingAppKey] = next;
    }
    await _persistPersonalSettings();
  }

  /// Clears in-memory [landingApp] back to automatic without erasing the
  /// cached preference stored for an account.
  void clearLandingApp() {
    if (landingApp.value != null) landingApp.value = null;
  }

  /// Ordered grantable app ids pinned to the top of the drawer (#4662). Cached
  /// per Quark and account in personal settings (never device-wide) and kept
  /// current from `GET /auth/status` and `PUT /users/me/landing-app`.
  final ValueNotifier<List<String>> pinnedApps = ValueNotifier(const []);

  static List<String> _normalizePinnedApps(Iterable<String> appIds) {
    final seen = <String>{};
    return List<String>.unmodifiable([
      for (final id in appIds)
        if (id.isNotEmpty && seen.add(id)) id,
    ]);
  }

  /// Updates [pinnedApps] in memory and caches it per Quark and account.
  ///
  /// Deduplicates while preserving pin order. Does nothing to persistent
  /// storage when there is no active host or username.
  Future<void> setPinnedApps(Iterable<String> appIds) async {
    final next = _normalizePinnedApps(appIds);
    if (!listEquals(pinnedApps.value, next)) pinnedApps.value = next;
    if (demoMode.value) return;
    final host = activeHost;
    final user = username;
    if (host == null || user == null) return;
    final hostKey = _hostKey(host);
    final slot = (_personalSettings[hostKey] ??= {})[user] ??= {};
    if (next.isEmpty) {
      if (!slot.containsKey(_pinnedAppsKey)) return;
      slot.remove(_pinnedAppsKey);
    } else {
      final existing = slot[_pinnedAppsKey];
      if (existing is List &&
          listEquals(existing.whereType<String>().toList(), next)) {
        return;
      }
      slot[_pinnedAppsKey] = next;
    }
    await _persistPersonalSettings();
  }

  /// Clears in-memory [pinnedApps] back to empty without erasing the cached
  /// preference stored for an account.
  void clearPinnedApps() {
    if (pinnedApps.value.isNotEmpty) pinnedApps.value = const [];
  }

  /// Whether the signed-in account holds [app].
  bool hasApp(String app) => effectiveApps.contains(app);

  /// Whether the signed-in account holds any app in [candidates].
  bool hasAnyApp(Iterable<String> candidates) =>
      candidates.any(effectiveApps.contains);

  /// The signed-in account's id on the current [activeHost], null without a
  /// session. Kept current by [AuthService.watchAccount] like [isAdmin], and
  /// what `UsersService.avatarUrl` is called with for the user's own picture.
  final ValueNotifier<int?> userId = ValueNotifier(null);

  /// The signed-in account's profile picture version in Unix milliseconds,
  /// null when it has none. Kept current like [userId]; passed to
  /// `UsersService.avatarUrl` so a changed picture is a new URL.
  final ValueNotifier<int?> avatarUpdatedAt = ValueNotifier(null);

  /// Whether the signed-in account's recovery phrase is shorter than a new
  /// one, so Settings → Account offers to make a new one (#3183). Kept
  /// current like [userId]; false without a session.
  final ValueNotifier<bool> shortRecoveryPhrase = ValueNotifier(false);

  /// The current [activeHost]'s beta feature flags (#2542). Settings'
  /// Maintenance section lists them. Kept current by `FeatureFlagsService.refresh` whenever
  /// [isAdmin] is, and when an admin flips one.
  final ValueNotifier<List<FeatureFlag>> featureFlags = ValueNotifier(const []);

  /// Whether the flag [key] is on in [featureFlags]. A flag the Quark does not
  /// list is off.
  bool isFeatureEnabled(String key) =>
      featureFlags.value.any((flag) => flag.key == key && flag.enabled);

  /// The theme color the app's theme wears (#2740): the user's own on the current
  /// [activeHost] when they have picked one, otherwise that Quark's default,
  /// otherwise [QuarkThemeColor.classic].
  ///
  /// Derived state, never assigned directly: [setQuarkThemeColor], [setUserThemeColor]
  /// and a change of host recompute it.
  final ValueNotifier<QuarkThemeColor> themeColor = ValueNotifier(
    QuarkThemeColor.classic,
  );

  /// The current [activeHost]'s default theme color as its storage string, empty
  /// when its admin has not chosen one. Null until `GET /settings/public` has
  /// answered for this host. Change it with [setQuarkThemeColor].
  ValueListenable<String?> get quarkThemeColor => _quarkThemeColor;
  final ValueNotifier<String?> _quarkThemeColor = ValueNotifier(null);

  /// The signed-in user's own theme color on the current [activeHost] as its
  /// storage string, empty when they follow the Quark's. Null without a
  /// session and until `GET /settings/me` has answered. Change it with
  /// [setUserThemeColor].
  ValueListenable<String?> get userThemeColor => _userThemeColor;
  final ValueNotifier<String?> _userThemeColor = ValueNotifier(null);

  /// The storage string last resolved into [themeColor] on each Quark, keyed by
  /// [_hostKey], so the sign-in page wears a Quark's color before anything
  /// has been fetched. A Quark on the default theme color has no entry.
  Map<String, String> _themeColors = {};

  /// Whether terms have been accepted **for the current [activeHost]**.
  ///
  /// Derived state — never assign to it directly. It is recomputed by
  /// [_publishActiveHost] whenever the active host changes and by
  /// [acceptTerms]. The router listens to it to redirect to the terms page for
  /// a Quark the user hasn't accepted terms for yet.
  final ValueNotifier<bool> hasAcceptedTerms = ValueNotifier(false);

  /// Hosts the user has accepted the terms for, keyed by [_hostKey].
  Set<String> _acceptedTermsHosts = {};

  /// What the Files landing greets the user with on the current [activeHost]
  /// (#2022).
  ///
  /// Derived state, recomputed by [_publishActiveHost] like
  /// [hasAcceptedTerms]. Change it with [welcomeNewOwner], [greetSignIn] and
  /// [dismissFilesWelcome].
  final ValueNotifier<FilesWelcome> filesWelcome = ValueNotifier(
    FilesWelcome.none,
  );

  /// Hosts whose new owner has not dismissed the welcome card yet, keyed by
  /// [_hostKey]. Persisted, so the card survives a reload.
  Set<String> _ownerWelcomeHosts = {};

  /// The host an explicit sign-in just happened on, keyed by [_hostKey].
  /// Memory only: a reload or a launch on a stored session greets nobody.
  String? _signInGreetingHost;

  /// Counts the sign-ins since the app opened, an owner finishing setup
  /// included. A launch on a stored session does not count. It moves once the
  /// session and username are both stored (#5571).
  final ValueNotifier<int> signIns = ValueNotifier(0);

  /// Notifies listeners whenever [activeHost] changes — a host added, edited,
  /// removed, or selected.
  ///
  /// The router listens to this so the terms/login gate re-runs the moment a
  /// Quark is connected for the first time. Without it the redirect only fired
  /// on the next unrelated navigation, so terms showed up late (#1623).
  final ValueNotifier<String?> activeHostNotifier = ValueNotifier(null);

  /// Holds a JSON object of host key -> token. Pre-#1645 builds wrote a bare
  /// token string here instead; [load] migrates that onto the active host.
  static const _sessionTokenKey = 'session_token';

  /// Set once an iPhone's saved sign-ins can be read while it is locked.
  static const _signInMovedKey = 'signInReadableWhileLocked';
  static const _acceptedTermsHostsKey = 'acceptedTermsHosts';
  static const _ownerWelcomeHostsKey = 'ownerWelcomeHosts';
  static const _demoModeKey = 'demoMode';
  // The personal preferences' device-wide keys, also the fields of a
  // [_personalSettings] slot. The editor's predate AppSettings holding them.
  static const _themeModeKey = 'themeMode';
  static const _refreshIntervalKey = 'refreshIntervalSeconds';
  static const _documentAutoSaveKey = 'document_editor_auto_save';
  static const _documentDarkPageKey = 'document_editor_dark_page';
  static const _photoDownloadFormatKey = 'photoDownloadFormat';

  /// Followed by the file extension a download format was picked for.
  static const _downloadFormatKeyPrefix = 'downloadFormat.';
  static const _removeDownloadLocationKey = 'removeDownloadLocation';
  static const _removeDownloadCameraKey = 'removeDownloadCamera';
  static const _highContrastKey = 'highContrast';
  static const _leftHandedKey = 'leftHanded';
  static const _replayGainModeKey = 'replayGainMode';
  static const _longAudioSpeedKey = 'longAudioSpeed';
  static const _musicVolumeKey = 'musicVolume';
  static const _chatVoiceSpeedKey = 'chatVoiceSpeed';
  static const _readAloudSpeedKey = 'readAloudSpeed';
  static const _readAloudVoicesKey = 'readAloudVoices';

  /// Holds [readerSettings]: a JSON object in a [_personalSettings] slot, or
  /// the same object as a JSON string device-wide when no account is signed
  /// in.
  static const _readerSettingsKey = 'readerSettings';

  /// Holds [pdfViewSettings] device-wide: a JSON object with one entry per
  /// orientation name plus shared pageColor and trimMargins, as a string.
  static const _pdfViewSettingsKey = 'pdfViewSettings';
  static const _readerTipsSeenKey = 'readerTipsSeen';
  static const _pdfReaderTipsSeenKey = 'pdfReaderTipsSeen';

  /// Holds measured per-book [PdfMarginTrim] entries device-wide (#4904): a
  /// JSON object mapping book key -> trim JSON.
  static const _pdfMarginTrimsKey = 'pdfMarginTrims';
  static const _photoPreviewCacheBytesKey = 'photoPreviewCacheBytes';
  // The photo map's, landing app's, and pinned apps' fields of a [_personalSettings] slot, never device-wide.
  static const _photoMapEnabledKey = 'photoMapEnabled';
  static const _photoMapTilesKey = 'photoMapTiles';
  static const _photoMapCustomTileUrlKey = 'photoMapCustomTileUrl';
  static const _landingAppKey = 'landingApp';
  static const _pinnedAppsKey = 'pinnedApps';
  static const _drawerOrderKey = 'drawerOrder';
  static const _drawerMoreAppsExpandedKey = 'drawerMoreAppsExpanded';
  static const _musicEqualizerKey = 'musicEqualizer';

  /// Holds the chosen view's slug.
  static const _defaultCalendarViewKey = 'defaultCalendarView';
  static const _photoSortFieldKey = 'photoSortField';
  static const _photoSortOrderKey = 'photoSortOrder';
  static const _stackPhotosKey = 'stackPhotos';
  static const _unstackedPhotoStacksKey = 'unstackedPhotoStacks';
  static const _customOrderAlbumsKey = 'customOrderAlbums';

  /// Holds each pick as the stack id and the photo id joined by a tab.
  static const _photoStackPicksKey = 'photoStackPicks';
  static const _albumSortKey = 'albumSort';
  static const _lastUploadSerialKey = 'lastUploadSerial';
  static const _fileListColumnsKey = 'fileListColumns';
  static const _fileBrowserViewModeKey = 'fileBrowserViewMode';

  /// Holds a JSON object of host key -> username. Absent for a session that
  /// predates it.
  static const _usernamesKey = 'usernames';

  /// Holds [_keyedAccounts] as JSON.
  static const _keyedAccountsKey = 'keyedAccounts';

  /// Holds [_personalSettings] as JSON.
  static const _personalSettingsKey = 'personalSettings';

  /// Holds a JSON object of host key -> resolved theme color storage string.
  static const _themeColorsKey = 'themeColors';

  /// Holds a JSON object of [_certificateKey] -> certificate SHA-256.
  static const _hostCertificatesKey = 'hostCertificates';

  /// The SHA-256 of the self-signed certificate each saved Quark presented the
  /// first time the app connected to it, keyed by [_certificateKey] (#2721).
  ///
  /// Keyed by `host:port` rather than held on [HostEntry]: the WebSocket, the
  /// media proxy and the app-wide `HttpOverrides` know only the authority they
  /// dialed, and renaming a saved Quark keeps its pin while pointing it at a
  /// new address starts over. Pins for addresses no longer saved are dropped
  /// by [_saveHosts].
  final ValueNotifier<Map<String, String>> _certificates = ValueNotifier(
    const {},
  );

  /// The saved Quarks, by [_certificateKey], that presented a certificate
  /// other than their pin since the app started. Not persisted: the next
  /// handshake finds the mismatch again.
  final ValueNotifier<Set<String>> _certificateMismatches = ValueNotifier(
    const {},
  );

  /// Holds a JSON object of [_certificateKey] -> forgotten certificate SHA-256.
  static const _forgottenCertificatesKey = 'forgottenHostCertificates';

  /// The pin each saved Quark had when the user chose Forget certificate,
  /// keyed by [_certificateKey] (#3182). While a Quark is here, the next
  /// certificate it presents is not pinned on first use but held in
  /// [_pendingCertificates] until the user compares and trusts it. Persisted,
  /// so a restart does not turn that next certificate into a blind pin.
  final ValueNotifier<Map<String, String>> _forgottenCertificates =
      ValueNotifier(const {});

  /// The certificate each forgotten Quark presented since, waiting for
  /// [confirmCertificate]. Not persisted: the next handshake presents it
  /// again.
  final ValueNotifier<Map<String, String>> _pendingCertificates = ValueNotifier(
    const {},
  );

  /// Notifies when a certificate is pinned, forgotten or waiting for
  /// confirmation, or a saved Quark presents one that does not match its pin.
  late final Listenable certificatesChanged = Listenable.merge([
    _certificates,
    _certificateMismatches,
    _forgottenCertificates,
    _pendingCertificates,
  ]);

  /// Holds a JSON object of [_hostKey] -> forgotten identity public key
  /// (standard base64) (#4873).
  static const _forgottenIdentitiesKey = 'forgottenHostIdentities';

  /// The pinned identity public key each saved Quark had when the user chose
  /// Forget Quark ID, keyed by [_hostKey] (#4873). Persisted so a restart does
  /// not let trust-on-first-use blindly pin the next identity the server
  /// presents.
  final ValueNotifier<Map<String, String>> _forgottenIdentities = ValueNotifier(
    const {},
  );

  /// The verified identity public key each forgotten Quark presented since,
  /// waiting for [confirmIdentity]. Not persisted.
  final ValueNotifier<Map<String, String>> _pendingIdentities = ValueNotifier(
    const {},
  );

  /// The saved Quarks, by [_hostKey], whose `/identity` check failed since the
  /// app started, mapping to the presented Quark ID (or empty when none could
  /// be read). Not persisted.
  final ValueNotifier<Map<String, String>> _identityMismatches = ValueNotifier(
    const {},
  );

  /// Bumped whenever a host's pinned identity changes so listeners rebuild.
  final ValueNotifier<int> _identitiesVersion = ValueNotifier(0);

  /// Notifies when a Quark's server identity is pinned, forgotten, pending
  /// confirmation, or mismatched (#4873).
  late final Listenable identitiesChanged = Listenable.merge([
    _identitiesVersion,
    _identityMismatches,
    _forgottenIdentities,
    _pendingIdentities,
  ]);

  /// Pre-#1623 key: a single app-wide "terms accepted" bool. Read once on
  /// load and migrated into [_acceptedTermsHostsKey] so existing users aren't
  /// asked to re-accept for the Quark they're already using.
  static const _legacyAcceptedTermsKey = 'hasAcceptedTerms';

  void _restoreDeviceSettings() {
    final prefs = _prefs;
    if (prefs == null) return;
    highContrast.value = prefs.getBool(_highContrastKey) ?? false;
    leftHanded.value = prefs.getBool(_leftHandedKey) ?? false;
    replayGainMode.value =
        ReplayGainMode.parse(prefs.getString(_replayGainModeKey)) ??
        ReplayGainMode.off;
    longAudioSpeed.value = clampLongAudioSpeed(
      prefs.getDouble(_longAudioSpeedKey) ?? 1.0,
    );
    musicVolume.value = clampMusicVolume(
      prefs.getDouble(_musicVolumeKey) ?? 1.0,
    );
    final voiceSpeed = prefs.getDouble(_chatVoiceSpeedKey);
    chatVoiceSpeed.value = chatVoiceSpeeds.contains(voiceSpeed)
        ? voiceSpeed!
        : 1.0;
    readAloudSpeed.value = ReadAloudConfig.clampSpeed(
      prefs.getDouble(_readAloudSpeedKey) ?? ReadAloudConfig.defaultSpeed,
    );
    final previewBytes = prefs.getInt(_photoPreviewCacheBytesKey);
    photoPreviewCacheBytes.value =
        PhotoDiskCacheConfig.previewBudgetChoices.contains(previewBytes)
        ? previewBytes!
        : PhotoDiskCacheConfig.defaultPreviewBudgetBytes;
    final calendarViewRaw = prefs.getString(_defaultCalendarViewKey);
    defaultCalendarView.value = CalendarView.values
        .where((view) => view.slug == calendarViewRaw)
        .firstOrNull;

    final sortFieldRaw = prefs.getString(_photoSortFieldKey);
    photoSortField.value = PhotoSortField.values.firstWhere(
      (f) => f.apiValue == sortFieldRaw,
      orElse: () => PhotoSortField.taken,
    );
    final sortOrderRaw = prefs.getString(_photoSortOrderKey);
    photoSortOrder.value = PhotoSortOrder.values.firstWhere(
      (o) => o.apiValue == sortOrderRaw,
      orElse: () => PhotoSortOrder.desc,
    );

    stackPhotos.value = prefs.getBool(_stackPhotosKey) ?? true;
    unstackedPhotoStacks.value = {
      ...?prefs.getStringList(_unstackedPhotoStacksKey),
    };
    customOrderAlbums.value = {...?prefs.getStringList(_customOrderAlbumsKey)};
    photoStackPicks.value = {
      for (final entry in prefs.getStringList(_photoStackPicksKey) ?? [])
        if (entry.split('\t') case [final stack, final pick]) stack: pick,
    };

    final albumSortRaw = prefs.getString(_albumSortKey);
    albumSort.value = AlbumSort.values.firstWhere(
      (s) => s.id == albumSortRaw,
      orElse: () => AlbumSort.nameAsc,
    );

    // A name this build does not know means the list was written by another
    // build; the default is safer than half of someone else's choice.
    final columnsRaw = prefs.getStringList(_fileListColumnsKey);
    final columnsByName = FileListColumn.values.asNameMap();
    fileListColumns.value =
        columnsRaw == null || !columnsRaw.every(columnsByName.containsKey)
        ? defaultFileListColumns
        : {for (final name in columnsRaw) columnsByName[name]!};
    drawerMoreAppsExpanded.value =
        prefs.getBool(_drawerMoreAppsExpandedKey) ?? false;
    fileBrowserViewMode.value = FileBrowserViewMode.parse(
      prefs.getString(_fileBrowserViewModeKey),
    );
  }

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    _preDemoSnapshot = null;
    _demoPrefs.clear();
    _restoreDeviceSettings();

    final hostsJson = _prefs!.getString('hosts') ?? '[]';
    try {
      final decoded = jsonDecode(hostsJson) as List;
      // Normalize on load, not just on add/update: an entry persisted by an
      // older build (or any path that skipped normalization) would otherwise
      // stay schemeless forever and keep resolving to plain HTTP.
      _hosts = decoded
          .map(
            (e) =>
                _normalizeHost(HostEntry.fromJson(e as Map<String, dynamic>)),
          )
          .toList();
    } catch (_) {
      debugPrint('[app_settings.dart] Error in catch block');
      _hosts = [];
    }

    _activeIndex =
        _prefs!.getInt('activeHostIndex') ?? (_hosts.isEmpty ? -1 : 0);

    // Read raw here, but decode below: a pre-#1645 bare token has to be
    // attributed to a host, and the active host is not settled until the
    // default-host block has run.
    final storedTokens = kIsWeb
        // On web, use shared_preferences (localStorage) — flutter_secure_storage
        // requires HTTPS and will fail over plain HTTP during development.
        ? _prefs!.getString(_sessionTokenKey)
        : await _readSessionTokens();

    final storedTermsHosts = _prefs!.getStringList(_acceptedTermsHostsKey);
    _acceptedTermsHosts = storedTermsHosts?.toSet() ?? {};
    _ownerWelcomeHosts =
        _prefs!.getStringList(_ownerWelcomeHostsKey)?.toSet() ?? {};
    _signInGreetingHost = null;

    _usernames = _decodeHostMap(_prefs!.getString(_usernamesKey));
    _keyedAccounts = _decodeKeyedAccounts(_prefs!.getString(_keyedAccountsKey));
    _themeColors = _decodeHostMap(_prefs!.getString(_themeColorsKey));
    _personalSettings = _decodePersonalSettings(
      _prefs!.getString(_personalSettingsKey),
    );
    _certificates.value = _decodeHostMap(
      _prefs!.getString(_hostCertificatesKey),
    );
    _certificateMismatches.value = const {};
    _forgottenCertificates.value = _decodeHostMap(
      _prefs!.getString(_forgottenCertificatesKey),
    );
    _pendingCertificates.value = const {};
    _forgottenIdentities.value = _decodeHostMap(
      _prefs!.getString(_forgottenIdentitiesKey),
    );
    _pendingIdentities.value = const {};
    _identityMismatches.value = const {};
    _quarkThemeColor.value = null;
    _userThemeColor.value = null;

    // If no hosts configured and running in debug (local development), add a local loopback
    // host appropriate for the running platform so developers can quickly connect.
    if (_hosts.isEmpty) {
      if (kDebugMode) {
        // Targets the plain-HTTP dev server (`make serve/backend`), which
        // listens on :8080 only in insecure mode. Scheme and port move
        // together: :8080 is never served over TLS, so `https://localhost:8080`
        // would connect to nothing. To develop against the secure server
        // (`make serve/backend/secure`, TLS on :443) point this at
        // `https://localhost` instead — its self-signed cert is accepted by
        // badCertificateCallback in AuthenticatedService for local-trust hosts.
        final loopback =
            !kIsWeb && defaultTargetPlatform == TargetPlatform.android
            ? 'http://$emulatorHostAlias:8080'
            : 'http://localhost:8080';
        _hosts = [HostEntry(name: 'Local', hostAddress: loopback)];
      } else if (kIsWeb) {
        // On the web the app is served by the Quark itself, so target it.
        _hosts = [HostEntry(name: 'Default', hostAddress: '/')];
      } else {
        // A native app is separate from the Quark it talks to, so start on
        // the hostname every device advertises — the one on the QR card.
        _hosts = [HostEntry(name: 'Quark', hostAddress: 'https://quark.local')];
      }
      _activeIndex = 0;
      await _saveHosts();
    }

    // Decode the token store now that the active host is settled. A JSON object
    // is the current shape; anything else is the pre-#1645 bare token string,
    // which belongs to whichever Quark the user was last on. With no host to
    // attribute it to we leave it for a later launch, exactly as the legacy
    // terms bool below does.
    final legacyToken = _decodeSessionTokens(storedTokens);
    final savedHost = _savedHostEntry?.hostAddress;
    final attributed = legacyToken != null && savedHost != null;
    if (attributed) _sessionTokens[_hostKey(savedHost)] = legacyToken;
    // A token an earlier build persisted for a cookie-session host leaves
    // storage here (#2156). The browser has had the cookie since that login.
    if (_markCookieSessions() || attributed) await _persistSessionTokens();

    // Migrate the legacy app-wide bool now that the active host is settled.
    // Only migrate once there is a host to attribute the acceptance to — with
    // none configured we leave the legacy key for a later launch to pick up.
    if (storedTermsHosts == null &&
        (_prefs!.getBool(_legacyAcceptedTermsKey) ?? false)) {
      if (savedHost != null) {
        _acceptedTermsHosts.add(_hostKey(savedHost));
        await _persistAcceptedTermsHosts();
        await _prefs!.remove(_legacyAcceptedTermsKey);
      }
    }

    // Last, so nothing above mistakes the demo Quark for a saved one.
    demoMode.value = _prefs!.getBool(_demoModeKey) ?? false;
    _publishActiveHost();
  }

  /// The saved Quarks, which never include the demo one. In demo mode
  /// [activeIndex] is still the saved Quark the app goes back to.
  List<HostEntry> get hosts => List.unmodifiable(_hosts);
  int get activeIndex => _activeIndex;

  /// Session token for the current [activeHost], set after a successful login
  /// or setup. Persisted — survives app restarts.
  /// Populated by [AuthService] after login/setup; consumed by [FilesService].
  ///
  /// Null for a Quark the user has never signed into, which is what sends them
  /// to login on switching hosts without waiting on a 401 that an unreachable
  /// Quark would never send (#1645).
  ///
  /// It answers "is the user signed in?". For a cookie session (see
  /// [usesCookieSession]) it is [cookieSessionMarker], not a credential:
  /// whatever sends the token reads [bearerToken].
  String? get sessionToken => sessionTokenFor(activeHost);

  /// The token to send to the current [activeHost] as a credential, in an
  /// `Authorization: Bearer` header or a `?token=` query parameter.
  ///
  /// Null when signed out, and for a cookie session, where the browser sends
  /// the `session` cookie itself and the request carries no token (#2156).
  String? get bearerToken {
    final token = sessionToken;
    return token == cookieSessionMarker ? null : token;
  }

  /// Whether the last [load] could not read the saved sign-ins, so a null
  /// [sessionToken] does not mean signed out. A background run on a phone that
  /// was not unlocked since it restarted sees this (#5602).
  bool get sessionUnreadable => _sessionUnreadable;
  bool _sessionUnreadable = false;

  /// Lets a background run on a locked iPhone read the sign-ins and pairings
  /// an earlier version saved as readable only while unlocked (#5602).
  ///
  /// `main` awaits it once per launch, before anything else can write them. It
  /// does nothing once every item has moved, and tries again on the next
  /// launch when one did not.
  Future<void> keepSignInReadableWhileLocked() async {
    if (demoMode.value) return;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    if (_prefs?.getBool(_signInMovedKey) ?? false) return;
    final moved = await moveSignInItems([
      _sessionTokenKey,
      for (final host in _hosts)
        ...DevicePairingStore.storageKeys(host.hostAddress),
    ]);
    if (moved) await _prefs?.setBool(_signInMovedKey, true);
  }

  /// Session token stored for [hostAddress], if any.
  String? sessionTokenFor(String? hostAddress) => switch (hostAddress) {
    null => null,
    demoHostAddress => demoMode.value ? demoSessionToken : null,
    _ => _sessionTokens[_hostKey(hostAddress)],
  };

  /// Stores [token] against the current [activeHost], or clears it when null.
  /// For a cookie session (see [usesCookieSession]) [cookieSessionMarker] is
  /// stored in its place, so the token itself is neither held nor persisted.
  ///
  /// With no host configured there is nothing to attribute a token to, so
  /// storage is left alone — but the notifier still publishes the null that
  /// [sessionToken] now reports.
  ///
  /// A token that could not be persisted is dropped again before the error
  /// propagates, so a failed sign-in never leaves a session behind in memory.
  ///
  /// In demo mode nothing is stored: clearing the session ends the demo.
  Future<void> setSessionToken(String? token) async {
    if (demoMode.value) {
      if (token == null) await setDemoMode(false);
      return;
    }
    final host = activeHost;
    final previous = sessionToken;
    if (host != null && token != previous) {
      final key = _hostKey(host);
      void put(String? value) {
        if (value == null) {
          _sessionTokens.remove(key);
        } else {
          _sessionTokens[key] = value;
          _markCookieSessions();
        }
      }

      put(token);
      try {
        await _persistSessionTokens();
      } catch (_) {
        put(previous);
        rethrow;
      }
      if (token == null) {
        await forgetSessionKeysForHost(host);
      }
    }
    sessionTokenNotifier.value = sessionToken;
  }

  /// The username signed in on the current [activeHost], or null when this
  /// Quark's session predates the app recording it.
  String? get username => usernameFor(activeHost);

  /// The username stored for [hostAddress], if any.
  String? usernameFor(String? hostAddress) => switch (hostAddress) {
    null => null,
    demoHostAddress => demoMode.value ? demoUsername : null,
    _ => _usernames[_hostKey(hostAddress)],
  };

  /// Stores [name] against the current [activeHost], or forgets it when null.
  ///
  /// Every sign-in ends here with its session already stored, so this is also
  /// where the unsaved document drafts of any other account that used this
  /// Quark on this device are erased (#5390).
  Future<void> setUsername(String? name) async {
    if (demoMode.value) return;
    final host = activeHost;
    if (host != null && name != null && sessionToken != null) {
      unawaited(documentDraftStore.openAccount(host, name));
    }
    if (host == null || name == username) return;
    if (name != null) {
      _usernames[_hostKey(host)] = name;
    } else {
      _usernames.remove(_hostKey(host));
    }
    // Another account on this Quark wears its own preferences from here on.
    _restorePersonalSettings();
    await _prefs?.setString(_usernamesKey, jsonEncode(_usernames));
  }

  /// Puts the current Quark and account's personal preferences into
  /// [themeMode], [refreshInterval], [documentAutoSave], [documentDarkPage],
  /// [photoDownloadFormat], [removeDownloadLocation],
  /// [removeDownloadCamera], [drawerOrder], [musicEqualizer] and the photo map
  /// ([photoMapEnabled], [photoMapTiles], [photoMapCustomTileUrl]), before
  /// anything is fetched, so the sign-in page and an unreachable Quark show
  /// them too (#1914).
  ///
  /// An account with no slot yet takes this device's own values, which is
  /// what it had before #1914, and they become its slot: that is what
  /// `SettingsService.refreshPersonalSettings` then sends the account once.
  void _restorePersonalSettings() {
    final host = activeHost;
    final user = username;
    final slot = demoMode.value || host == null || user == null
        ? null
        : _personalSettings[_hostKey(host)]?[user];
    Object? read(String key) => slot?[key] ?? _prefs?.get(key);
    final interval = read(_refreshIntervalKey);
    final autoSave = read(_documentAutoSaveKey);
    final darkPage = read(_documentDarkPageKey);
    final stripLocation = read(_removeDownloadLocationKey);
    final stripCamera = read(_removeDownloadCameraKey);
    final mapEnabled = slot?[_photoMapEnabledKey];
    final mapCustomUrl = slot?[_photoMapCustomTileUrlKey];
    final storedLanding = sessionToken == null ? null : slot?[_landingAppKey];
    landingApp.value = storedLanding is String && storedLanding.isNotEmpty
        ? storedLanding
        : null;
    final storedPinned = sessionToken == null ? null : slot?[_pinnedAppsKey];
    pinnedApps.value = storedPinned is List
        ? _normalizePinnedApps(storedPinned.whereType<String>())
        : const [];
    final storedOrder = slot?[_drawerOrderKey];
    drawerOrder.value = storedOrder is List
        ? List.unmodifiable(storedOrder.whereType<String>())
        : const [];
    themeMode.value =
        ThemeMode.values.asNameMap()[read(_themeModeKey)] ?? ThemeMode.system;
    refreshInterval.value = interval is int ? interval : 15;
    documentAutoSave.value = autoSave is bool ? autoSave : true;
    documentDarkPage.value = darkPage is bool ? darkPage : false;
    photoDownloadFormat.value =
        PhotoDownloadFormat.parse(read(_photoDownloadFormatKey)) ??
        PhotoDownloadFormat.original;
    removeDownloadLocation.value = stripLocation is bool
        ? stripLocation
        : DownloadStrip.defaults.location;
    removeDownloadCamera.value = stripCamera is bool
        ? stripCamera
        : DownloadStrip.defaults.camera;
    photoMapEnabled.value = mapEnabled is bool ? mapEnabled : true;
    photoMapTiles.value =
        PhotoMapTileSource.parse(slot?[_photoMapTilesKey]) ??
        PhotoMapTileSource.quark;
    photoMapCustomTileUrl.value = mapCustomUrl is String ? mapCustomUrl : '';
    musicEqualizer.value = EqualizerSettings.fromJson(
      slot?[_musicEqualizerKey],
    );
    if (demoMode.value || slot != null || host == null || user == null) return;
    (_personalSettings[_hostKey(host)] ??= {})[user] = {
      _themeModeKey: themeMode.value.name,
      _refreshIntervalKey: refreshInterval.value,
      _documentAutoSaveKey: documentAutoSave.value,
      _documentDarkPageKey: documentDarkPage.value,
      _photoDownloadFormatKey: photoDownloadFormat.value.name,
      _removeDownloadLocationKey: removeDownloadLocation.value,
      _removeDownloadCameraKey: removeDownloadCamera.value,
    };
    unawaited(_persistPersonalSettings());
  }

  /// Records [value] under [key] in the current Quark and account's slot. A
  /// Quark with no username stored has no slot; the device-wide value its
  /// setter also writes is what stands.
  Future<void> _savePersonalSetting(String key, Object value) async {
    if (demoMode.value) return;
    final host = activeHost;
    final user = username;
    if (host == null || user == null || host == demoHostAddress) return;
    ((_personalSettings[_hostKey(host)] ??= {})[user] ??= {})[key] = value;
    await _persistPersonalSettings();
  }

  Future<void> _persistPersonalSettings() async {
    if (demoMode.value) return;
    await _prefs?.setString(
      _personalSettingsKey,
      jsonEncode(_personalSettings),
    );
  }

  ({bool auth, bool recovery})? _keyedEntry(
    String username, {
    String? hostAddress,
  }) {
    if (username.isEmpty) return null;
    final host = hostAddress ?? activeHost ?? apiBaseUrl;
    if (host == demoHostAddress) return null;
    return _keyedAccounts[_hostKey(host)]?[username];
  }

  /// Whether this device has already authenticated [username] on [hostAddress]
  /// (or the active Quark) with a derived auth key (#2784).
  bool hasKeyedAuth(String username, {String? hostAddress}) =>
      _keyedEntry(username, hostAddress: hostAddress)?.auth ?? false;

  /// Whether this device has already seen [username] on [hostAddress] (or the
  /// active Quark) hold or rotate a derived recovery key (#2784).
  bool hasKeyedRecovery(String username, {String? hostAddress}) =>
      _keyedEntry(username, hostAddress: hostAddress)?.recovery ?? false;

  /// Pins that [username] on [hostAddress] (or the active Quark) uses keyed
  /// auth and/or recovery, monotonically without downgrading existing flags
  /// (#2784).
  Future<void> recordKeyedAccount(
    String username, {
    bool auth = false,
    bool recovery = false,
    String? hostAddress,
  }) async {
    if (demoMode.value) return;
    if (username.isEmpty || (!auth && !recovery)) return;
    final host = hostAddress ?? activeHost ?? apiBaseUrl;
    if (host == demoHostAddress) return;
    final hostKey = _hostKey(host);
    final prev = _keyedAccounts[hostKey]?[username];
    final nextAuth = (prev?.auth ?? false) || auth;
    final nextRecovery = (prev?.recovery ?? false) || recovery;
    if (prev != null &&
        prev.auth == nextAuth &&
        prev.recovery == nextRecovery) {
      return;
    }
    (_keyedAccounts[hostKey] ??= {})[username] = (
      auth: nextAuth,
      recovery: nextRecovery,
    );
    await _persistKeyedAccounts();
  }

  Future<void> _persistKeyedAccounts() async {
    if (demoMode.value) return;
    await _prefs?.setString(
      _keyedAccountsKey,
      jsonEncode({
        for (final host in _keyedAccounts.entries)
          host.key: {
            for (final user in host.value.entries)
              user.key: {
                'auth': user.value.auth,
                'recovery': user.value.recovery,
              },
          },
      }),
    );
  }

  /// Reads a stored [_keyedAccounts] map, empty when absent or unreadable.
  Map<String, Map<String, ({bool auth, bool recovery})>> _decodeKeyedAccounts(
    String? stored,
  ) {
    if (stored == null || stored.isEmpty) return {};
    try {
      final decoded = jsonDecode(stored);
      if (decoded is! Map) return {};
      final result = <String, Map<String, ({bool auth, bool recovery})>>{};
      for (final host in decoded.entries) {
        final users = host.value;
        if (users is! Map) continue;
        final hostMap = <String, ({bool auth, bool recovery})>{};
        for (final user in users.entries) {
          final flags = user.value;
          if (flags is! Map) continue;
          hostMap['${user.key}'] = (
            auth: flags['auth'] == true,
            recovery: flags['recovery'] == true,
          );
        }
        if (hostMap.isNotEmpty) {
          result['${host.key}'] = hostMap;
        }
      }
      return result;
    } catch (_) {
      debugPrint('[app_settings.dart] Unreadable keyed accounts store');
      return {};
    }
  }

  /// Reads a stored [_personalSettings], empty when there is none or it
  /// cannot be read.
  Map<String, Map<String, Map<String, Object>>> _decodePersonalSettings(
    String? stored,
  ) {
    if (stored == null || stored.isEmpty) return {};
    try {
      final decoded = jsonDecode(stored) as Map<String, dynamic>;
      return {
        for (final host in decoded.entries)
          host.key: {
            for (final user in (host.value as Map<String, dynamic>).entries)
              user.key: Map<String, Object>.from(user.value as Map),
          },
      };
    } catch (_) {
      debugPrint('[app_settings.dart] Unreadable personal settings store');
      return {};
    }
  }

  /// Reads a stored JSON object of host key -> string, empty when there is
  /// none or it cannot be read.
  Map<String, String> _decodeHostMap(String? stored) {
    if (stored == null || stored.isEmpty) return {};
    try {
      final decoded = jsonDecode(stored);
      if (decoded is Map) return decoded.map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {
      debugPrint('[app_settings.dart] Unreadable per-host store');
    }
    return {};
  }

  /// Records the current [activeHost]'s default theme color, null when it is not
  /// known, and recomputes [themeColor].
  Future<void> setQuarkThemeColor(String? stored) {
    _quarkThemeColor.value = stored;
    return _resolveThemeColor();
  }

  /// Records the signed-in user's own theme color on the current [activeHost] —
  /// empty to follow the Quark's, null when it is not known, as after signing
  /// out — and recomputes [themeColor].
  Future<void> setUserThemeColor(String? stored) {
    _userThemeColor.value = stored;
    return _resolveThemeColor();
  }

  /// Captures the current [activeHost]'s theme color state and returns a
  /// function that puts it back: both stored values and what the host has
  /// cached.
  ///
  /// For undoing a pick that was applied before its save failed. Setting the
  /// previous value back is not enough when that value was null, because
  /// resolving then falls back to the cache, which the pick already overwrote
  /// (#2773). After a change of host only the old host's cache is put back.
  Future<void> Function() snapshotThemeColor() {
    final host = activeHost;
    final inDemo = demoMode.value || host == demoHostAddress;
    final key = inDemo || host == null ? null : _hostKey(host);
    final user = _userThemeColor.value;
    final quark = _quarkThemeColor.value;
    final cached = key == null ? null : _themeColors[key];
    return () async {
      if (key != null && !demoMode.value) {
        if (cached == null) {
          _themeColors.remove(key);
        } else {
          _themeColors[key] = cached;
        }
        await _persistThemeColors();
      }
      if (activeHost != host) return;
      _userThemeColor.value = user;
      _quarkThemeColor.value = quark;
      await _resolveThemeColor();
    };
  }

  /// Recomputes [themeColor] for the current [activeHost] and caches what it
  /// resolved to against that host.
  ///
  /// The user's own theme color wins. When they follow the Quark and its default
  /// is known, that is used. With either one unknown (signed out, not fetched
  /// yet, a failed fetch) the host's cached theme color stands, so the sign-in
  /// page keeps the color the user last saw there; a host with nothing cached
  /// takes the Quark's default.
  ///
  /// [themeColor] is set before the first await.
  Future<void> _resolveThemeColor() async {
    final host = activeHost;
    final inDemo = demoMode.value || host == demoHostAddress;
    final key = inDemo || host == null ? null : _hostKey(host);
    final user = _userThemeColor.value;
    final quark = _quarkThemeColor.value;
    final resolved = user != null && user.isNotEmpty
        ? user
        : user != null && quark != null
        ? quark
        : _themeColors[key] ?? quark ?? '';
    themeColor.value = QuarkThemeColor.parse(resolved);
    if (key == null || (_themeColors[key] ?? '') == resolved) return;
    if (resolved.isEmpty) {
      _themeColors.remove(key);
    } else {
      _themeColors[key] = resolved;
    }
    await _persistThemeColors();
  }

  Future<void> _persistThemeColors() async {
    if (demoMode.value) return;
    await _prefs?.setString(_themeColorsKey, jsonEncode(_themeColors));
  }

  /// Reads [stored] into [_sessionTokens].
  ///
  /// Returns a pre-#1645 bare token string when that is what was stored, for
  /// the caller to attribute to a host; null when the store was already a map,
  /// empty, or unreadable.
  String? _decodeSessionTokens(String? stored) {
    // Reassigned, never merged: [load] rebuilds every other field from the
    // store too, and keeping stale entries would leave a signed-out user
    // holding a token the store no longer has.
    _sessionTokens = {};
    if (stored == null || stored.isEmpty) return null;
    try {
      final decoded = jsonDecode(stored);
      if (decoded is Map) {
        _sessionTokens = decoded.map((k, v) => MapEntry('$k', '$v'));
        return null;
      }
    } catch (_) {
      // Not JSON at all — a bare token from a pre-#1645 build.
    }
    return stored;
  }

  /// Replaces the token held for every cookie-session host (see
  /// [usesCookieSession]) with [cookieSessionMarker], and returns whether
  /// anything changed.
  bool _markCookieSessions() {
    final held = [
      for (final e in _sessionTokens.entries)
        if (e.value != cookieSessionMarker && usesCookieSession(e.key)) e.key,
    ];
    for (final key in held) {
      _sessionTokens[key] = cookieSessionMarker;
    }
    return held.isNotEmpty;
  }

  /// Reads the raw token store from secure storage, or null when the platform
  /// cannot reach it.
  ///
  /// A Linux desktop with no Secret Service running (no GNOME Keyring or
  /// KWallet) fails every call (#3148). Treating that as "no session" lets the
  /// app start and send the user to login, where storing the session reports
  /// [Errors.keyringUnavailable], rather than failing launch.
  Future<String?> _readSessionTokens() async {
    _sessionUnreadable = false;
    try {
      return await signInStorage.read(key: _sessionTokenKey);
    } on PlatformException catch (e) {
      debugPrint('[app_settings.dart] Secure storage unreadable: $e');
      _sessionUnreadable = true;
      return null;
    }
  }

  /// Throws a [MessageException] carrying [Errors.keyringUnavailable] when
  /// secure storage cannot be written (#3148).
  Future<void> _persistSessionTokens() async {
    final encoded = jsonEncode(_sessionTokens);
    if (kIsWeb) {
      // Use shared_preferences (localStorage) on web — flutter_secure_storage
      // requires HTTPS and fails over plain HTTP in development.
      await _prefs?.setString(_sessionTokenKey, encoded);
      return;
    }
    try {
      await signInStorage.write(key: _sessionTokenKey, value: encoded);
      _sessionUnreadable = false;
    } on PlatformException catch (e) {
      debugPrint('[app_settings.dart] Secure storage write failed: $e');
      throw const MessageException(Errors.keyringUnavailable);
    }
  }

  String? get activeHost => activeHostEntry?.hostAddress;

  /// The whole saved entry for [activeHost], remote address included, or the
  /// demo Quark's in demo mode.
  HostEntry? get activeHostEntry =>
      demoMode.value ? _demoHost : _savedHostEntry;

  HostEntry? get _savedHostEntry =>
      (_activeIndex >= 0 && _activeIndex < _hosts.length)
      ? _hosts[_activeIndex]
      : null;

  /// Records [remoteAddress] on every saved entry for [hostAddress], or
  /// clears it when null. Saves only when something changed.
  Future<void> setRemoteAddress(String hostAddress, String? remoteAddress) =>
      _updateHosts(
        hostAddress,
        (h) => HostEntry(
          name: h.name,
          hostAddress: h.hostAddress,
          remoteAddress: remoteAddress,
          ownTailnet: h.ownTailnet,
          household: h.household,
          nodeName: h.nodeName,
          identityPublicKey: h.identityPublicKey,
        ),
      );

  /// Records whether the Quark is on the household's own network
  /// ([HostEntry.ownTailnet]) on every saved entry for [hostAddress].
  Future<void> setOwnTailnet(String hostAddress, bool ownTailnet) =>
      _updateHosts(
        hostAddress,
        (h) => HostEntry(
          name: h.name,
          hostAddress: h.hostAddress,
          remoteAddress: h.remoteAddress,
          ownTailnet: ownTailnet,
          household: h.household,
          nodeName: h.nodeName,
          identityPublicKey: h.identityPublicKey,
        ),
      );

  /// Records the support ID (#4543) on every saved entry for [hostAddress].
  /// A null or empty value keeps what is already saved, so the ID outlives
  /// remote access being turned off. Saves only when something changed.
  Future<void> setSupportInfo(
    String hostAddress, {
    String? household,
    String? nodeName,
  }) => _updateHosts(
    hostAddress,
    (h) => HostEntry(
      name: h.name,
      hostAddress: h.hostAddress,
      remoteAddress: h.remoteAddress,
      ownTailnet: h.ownTailnet,
      household: household == null || household.isEmpty
          ? h.household
          : household,
      nodeName: nodeName == null || nodeName.isEmpty ? h.nodeName : nodeName,
      identityPublicKey: h.identityPublicKey,
    ),
  );

  /// Replaces every saved entry for [hostAddress] with [update]'s result, and
  /// saves when any entry changed.
  Future<void> _updateHosts(
    String hostAddress,
    HostEntry Function(HostEntry) update,
  ) async {
    if (demoMode.value) return;
    final key = _hostKey(hostAddress);
    var changed = false;
    for (var i = 0; i < _hosts.length; i++) {
      final h = _hosts[i];
      if (_hostKey(h.hostAddress) != key) continue;
      final next = update(h);
      if (mapEquals(next.toJson(), h.toJson())) continue;
      _hosts[i] = next;
      changed = true;
    }
    if (changed) await _saveHosts();
  }

  /// Publishes the current [activeHost] to [activeHostNotifier] and recomputes
  /// [hasAcceptedTerms], [filesWelcome] and [themeColor] for it.
  /// Every mutation of [_hosts] or [_activeIndex] must end with this call.
  ///
  /// [hasAcceptedTerms] is updated first so that a listener woken by either
  /// notifier sees both values already consistent with each other.
  void _publishActiveHost({bool restoredFromDemo = false}) {
    final host = activeHost;
    hasAcceptedTerms.value =
        demoMode.value ||
        host != null && _acceptedTermsHosts.contains(_hostKey(host));
    final key = host == null ? null : _hostKey(host);
    filesWelcome.value = _ownerWelcomeHosts.contains(key)
        ? FilesWelcome.newOwner
        : key != null && key == _signInGreetingHost
        ? FilesWelcome.signedIn
        : FilesWelcome.none;
    if (!restoredFromDemo) {
      // The theme colors in memory belong to the host they were fetched from. A
      // new host starts from its cached theme color until its own are fetched.
      if (host != activeHostNotifier.value) {
        _quarkThemeColor.value = null;
        _userThemeColor.value = null;
        clearApps();
        clearLandingApp();
        clearPinnedApps();
      }
      unawaited(_resolveThemeColor());
      _restorePersonalSettings();
    }
    // Tokens are per-host, so switching Quarks changes what [sessionToken]
    // reports; republish so no listener is left holding the old host's.
    sessionTokenNotifier.value = sessionToken;
    activeHostNotifier.value = host;
  }

  /// Normalized lookup key for a host address, so `https://Quark.local` and
  /// `https://quark.local/` count as the same Quark. Keys both the accepted
  /// terms and the session tokens.
  static String _hostKey(String hostAddress) {
    final trimmed = hostAddress.trim().toLowerCase();
    final withoutTrailingSlashes = trimmed.replaceAll(RegExp(r'/+$'), '');
    return withoutTrailingSlashes.isEmpty ? trimmed : withoutTrailingSlashes;
  }

  Future<void> _persistAcceptedTermsHosts() async {
    await _prefs?.setStringList(
      _acceptedTermsHostsKey,
      _acceptedTermsHosts.toList(),
    );
  }

  /// The `host:port` a TLS connection to [host] on [port] is pinned under.
  static String _certificateKey(String host, int port) =>
      '${host.toLowerCase()}:$port';

  /// [_certificateKey] for a saved or dialed address, whatever its scheme and
  /// path: `https://quark.local` and `wss://quark.local/api/v1/events` are the
  /// same server. Null for an address with no host, such as the web build's
  /// `/`.
  static String? _certificateKeyOf(String? address) {
    final uri = address == null ? null : Uri.tryParse(address.trim());
    if (uri == null || uri.host.isEmpty) return null;
    // Only TLS connections are pinned, so no explicit port means 443; `Uri`
    // knows that default for `https` but not for `wss`.
    return _certificateKey(uri.host, uri.hasPort ? uri.port : 443);
  }

  bool _isSavedCertificateKey(String key) =>
      _hosts.any((h) => _certificateKeyOf(h.hostAddress) == key);

  /// Whether a certificate that failed verification, with fingerprint
  /// [sha256], is the one the saved Quark at [address] is pinned to (#2721).
  ///
  /// Trust on first use: the first certificate a saved Quark presents is
  /// pinned and accepted; after that only the same certificate is, and any
  /// other is refused and reported by [certificateChangedFor] until
  /// [forgetCertificate]. After that, a new certificate is refused and held
  /// for [confirmCertificate] rather than pinned (#3182). An address that is
  /// not saved has nothing to pin against and is accepted — probing an
  /// address before saving it — so the caller must already have decided the
  /// host may present a self-signed certificate at all.
  ///
  /// Pinning runs only inside a `badCertificateCallback`, which the platform
  /// calls only for a certificate that failed chain verification. A
  /// certificate a public CA vouches for is never compared with the pin, and
  /// an expired pinned certificate still matches; both are fine for the
  /// self-signed certificates a Quark serves.
  ///
  /// An [isOwnTailnetAddress] is never pinned on first use: it is accepted
  /// only with the certificate the Quark is pinned to at home (#5660).
  ///
  /// Synchronous, because a `badCertificateCallback` is; the pin is written to
  /// storage in the background.
  bool trustCertificate(String address, String sha256) {
    final key = _certificateKeyOf(address);
    final homePin = _ownTailnetPin(key);
    if (homePin != null) return homePin == sha256;
    return key == null || _trustCertificateKey(key, sha256);
  }

  bool _trustCertificateKey(String key, String sha256) {
    if (!_isSavedCertificateKey(key)) return true;
    switch (checkCertificatePin(
      pinned: _certificates.value[key],
      presented: sha256,
    )) {
      case CertificatePinCheck.firstUse:
        final forgotten = _forgottenCertificates.value[key];
        if (forgotten != null && forgotten != sha256) {
          if (_pendingCertificates.value[key] != sha256) {
            _pendingCertificates.value = {
              ..._pendingCertificates.value,
              key: sha256,
            };
          }
          return false;
        }
        unawaited(_pinCertificateKey(key, sha256));
        return true;
      case CertificatePinCheck.match:
        return true;
      case CertificatePinCheck.mismatch:
        _certificateMismatches.value = {..._certificateMismatches.value, key};
        return false;
    }
  }

  /// [trustCertificate] for a client that was not built for one Quark, which
  /// knows only the [host] and [port] the TLS layer reports. A saved Quark's
  /// address is held to its own pin. Any other address — which on iOS can be
  /// the address a saved Quark's name resolved to — is accepted only with a
  /// certificate some saved Quark is pinned to (#3182), so with nothing
  /// pinned it is refused.
  bool trustReportedCertificate(String host, int port, String sha256) {
    final key = _certificateKey(host, port);
    final homePin = _ownTailnetPin(key);
    if (homePin != null) return homePin == sha256;
    if (_isSavedCertificateKey(key)) return _trustCertificateKey(key, sha256);
    return _certificates.value.containsValue(sha256);
  }

  /// Whether [address] is where a saved Quark on the household's own network
  /// answers this device directly ([HostEntry.ownTailnet], #5660). It is not
  /// an address on the home network, yet the Quark still presents its
  /// self-signed certificate there.
  bool isOwnTailnetAddress(String? address) =>
      _ownTailnetPin(_certificateKeyOf(address)) != null;

  /// The certificate a Quark reached at [key] over the household's own
  /// network must present: the one pinned at home, or empty, which no
  /// certificate matches, when there is none. Null when [key] is no such
  /// address.
  String? _ownTailnetPin(String? key) {
    if (key == null) return null;
    for (final h in _hosts) {
      if (!h.ownTailnet || _certificateKeyOf(h.remoteAddress) != key) continue;
      final home = _certificateKeyOf(h.hostAddress);
      return _certificates.value[home] ??
          _forgottenCertificates.value[home] ??
          '';
    }
    return null;
  }

  /// The SHA-256 of the certificate the Quark at [address] is pinned to,
  /// null when none is. For an uploader outside the app that checks the
  /// certificate itself (#4164).
  String? pinnedCertificateFor(String? address) {
    final key = _certificateKeyOf(address);
    final homePin = _ownTailnetPin(key);
    if (homePin != null) return homePin.isEmpty ? null : homePin;
    return _certificates.value[key];
  }

  /// Whether a certificate is pinned for the Quark at [hostAddress].
  bool hasCertificateFor(String? hostAddress) =>
      _certificates.value.containsKey(_certificateKeyOf(hostAddress));

  /// Whether the Quark at [hostAddress] presented a certificate other than
  /// its pin, and is being refused for it.
  bool certificateChangedFor(String? hostAddress) =>
      _certificateMismatches.value.contains(_certificateKeyOf(hostAddress));

  /// The SHA-256 of the certificate the Quark at [hostAddress] was pinned to
  /// before [forgetCertificate], while no new one has been trusted.
  String? forgottenCertificateFor(String? hostAddress) =>
      _forgottenCertificates.value[_certificateKeyOf(hostAddress)];

  /// The SHA-256 the Quark at [hostAddress] must present inside the tunnel
  /// (#5655), or empty when it never had a pin. After [forgetCertificate] the
  /// old pin still holds there until [confirmCertificate], so forgetting it
  /// never leaves the tunnel unchecked.
  String tunnelCertificateFor(String hostAddress) =>
      pinnedCertificateFor(hostAddress) ??
      forgottenCertificateFor(hostAddress) ??
      '';

  /// The SHA-256 of the certificate the forgotten Quark at [hostAddress]
  /// presented, refused until [confirmCertificate].
  String? pendingCertificateFor(String? hostAddress) =>
      _pendingCertificates.value[_certificateKeyOf(hostAddress)];

  /// Forgets the certificate pinned for the Quark at [hostAddress] — for a
  /// Quark that was reset or re-issued its certificate. The next certificate
  /// it presents is refused and held by [pendingCertificateFor] until the
  /// user compares its fingerprint and calls [confirmCertificate] (#3182).
  Future<void> forgetCertificate(String hostAddress) async {
    final key = _certificateKeyOf(hostAddress);
    if (key == null) return;
    final pinned = _certificates.value[key];
    if (pinned != null) {
      _forgottenCertificates.value = {
        ..._forgottenCertificates.value,
        key: pinned,
      };
      await _persistForgottenCertificates();
    }
    await _dropCertificateKey(key, keepForgotten: true);
  }

  /// Pins the certificate the Quark at [hostAddress] presented after
  /// [forgetCertificate], once the user has compared its fingerprint. Does
  /// nothing when none is waiting.
  Future<void> confirmCertificate(String hostAddress) async {
    final key = _certificateKeyOf(hostAddress);
    final pending = _pendingCertificates.value[key];
    if (key == null || pending == null) return;
    await _pinCertificateKey(key, pending);
  }

  /// Pins [sha256] for the saved Quark at [address] before the app has
  /// connected to it, when the user got the certificate's fingerprint from a
  /// trusted source: the QR code a signed-in browser shows (#2345). Every
  /// connection, the first included, must then present that certificate,
  /// rather than the first one seen being trusted.
  ///
  /// A Quark that already has a pin keeps it, so a QR code cannot replace a
  /// certificate the app has trusted; nor does one waiting after
  /// [forgetCertificate] get pinned this way. An address that is not saved has
  /// nothing to pin and is left alone.
  Future<void> pinCertificate(String address, String sha256) async {
    final key = _certificateKeyOf(address);
    if (key == null ||
        !_isSavedCertificateKey(key) ||
        _certificates.value.containsKey(key) ||
        _forgottenCertificates.value.containsKey(key)) {
      return;
    }
    await _pinCertificateKey(key, sha256.toLowerCase());
  }

  /// Pins [sha256] for [key] and drops anything forgotten or waiting for it.
  Future<void> _pinCertificateKey(String key, String sha256) async {
    _certificates.value = {..._certificates.value, key: sha256};
    await _dropCertificateKey(key, keepPin: true);
  }

  /// Drops every record of [key]: its pin unless [keepPin], what was
  /// forgotten for it unless [keepForgotten], and any mismatch or waiting
  /// certificate.
  Future<void> _dropCertificateKey(
    String key, {
    bool keepPin = false,
    bool keepForgotten = false,
  }) async {
    Map<String, String> without(Map<String, String> m) => {
      for (final e in m.entries)
        if (e.key != key) e.key: e.value,
    };
    _certificateMismatches.value = {
      for (final k in _certificateMismatches.value)
        if (k != key) k,
    };
    _pendingCertificates.value = without(_pendingCertificates.value);
    if (!keepForgotten && _forgottenCertificates.value.containsKey(key)) {
      _forgottenCertificates.value = without(_forgottenCertificates.value);
      await _persistForgottenCertificates();
    }
    if (!keepPin && _certificates.value.containsKey(key)) {
      _certificates.value = without(_certificates.value);
    }
    await _persistCertificates();
  }

  Future<void> _persistCertificates() async {
    await _prefs?.setString(
      _hostCertificatesKey,
      jsonEncode(_certificates.value),
    );
  }

  Future<void> _persistForgottenCertificates() async {
    await _prefs?.setString(
      _forgottenCertificatesKey,
      jsonEncode(_forgottenCertificates.value),
    );
  }

  bool _isSavedHostKey(String key) =>
      _hosts.any((h) => _hostKey(h.hostAddress) == key);

  /// The pinned Ed25519 identity public key (standard base64) for the saved
  /// Quark at [hostAddress], or null when none is pinned (#4873).
  String? pinnedIdentityFor(String? hostAddress) {
    if (hostAddress == null) return null;
    final key = _hostKey(hostAddress);
    for (final host in _hosts) {
      if (_hostKey(host.hostAddress) == key && host.identityPublicKey != null) {
        return host.identityPublicKey;
      }
    }
    return null;
  }

  /// The pinned Quark ID (`XXXX-XXXX-XXXX-XXXX`) for [hostAddress], or null.
  String? pinnedQuarkIdFor(String? hostAddress) =>
      quarkIdFromPublicKeyBase64(pinnedIdentityFor(hostAddress));

  /// Whether a server identity is pinned for [hostAddress].
  bool hasIdentityFor(String? hostAddress) =>
      pinnedIdentityFor(hostAddress) != null;

  /// Whether the Quark at [hostAddress] failed its server identity check and
  /// is currently blocked for sign-in.
  bool identityChangedFor(String? hostAddress) =>
      hostAddress != null &&
      _identityMismatches.value.containsKey(_hostKey(hostAddress));

  /// The Quark ID presented during the last mismatch for [hostAddress], or
  /// null when none was recorded (or when the server could not prove any ID).
  String? identityMismatchIdFor(String? hostAddress) {
    if (hostAddress == null) return null;
    final presented = _identityMismatches.value[_hostKey(hostAddress)];
    return presented == null || presented.isEmpty ? null : presented;
  }

  /// The identity public key [hostAddress] was pinned to before
  /// [forgetIdentity], while no new identity has been confirmed.
  String? forgottenIdentityFor(String? hostAddress) => hostAddress == null
      ? null
      : _forgottenIdentities.value[_hostKey(hostAddress)];

  /// The Quark ID [hostAddress] was pinned to before [forgetIdentity].
  String? forgottenQuarkIdFor(String? hostAddress) =>
      quarkIdFromPublicKeyBase64(forgottenIdentityFor(hostAddress));

  /// The verified identity public key a forgotten Quark at [hostAddress]
  /// presented, waiting for [confirmIdentity].
  String? pendingIdentityFor(String? hostAddress) => hostAddress == null
      ? null
      : _pendingIdentities.value[_hostKey(hostAddress)];

  /// The Quark ID of [pendingIdentityFor], or null.
  String? pendingQuarkIdFor(String? hostAddress) =>
      quarkIdFromPublicKeyBase64(pendingIdentityFor(hostAddress));

  /// Pins [publicKeyBase64] for the saved Quark at [hostAddress] when it has
  /// no pin yet and is not waiting after [forgetIdentity] (#4873).
  ///
  /// Never overwrites an existing pin or bypasses [forgetIdentity].
  Future<void> pinIdentity(String hostAddress, String publicKeyBase64) async {
    if (decodeIdentityPublicKey(publicKeyBase64) == null) return;
    final key = _hostKey(hostAddress);
    if (!_isSavedHostKey(key) ||
        pinnedIdentityFor(hostAddress) != null ||
        _forgottenIdentities.value.containsKey(key)) {
      return;
    }
    await _setHostIdentityKey(hostAddress, publicKeyBase64);
  }

  /// Re-pins [publicKeyBase64] when [hostAddress] was forgotten and the Quark
  /// presented the exact same identity it had before [forgetIdentity] (#4873).
  /// Returns true when the forgotten identity matched and was restored.
  Future<bool> restoreForgottenIdentity(
    String hostAddress,
    String publicKeyBase64,
  ) async {
    final key = _hostKey(hostAddress);
    final forgotten = _forgottenIdentities.value[key];
    if (forgotten == null || forgotten != publicKeyBase64) return false;
    await _setHostIdentityKey(hostAddress, publicKeyBase64);
    await _dropIdentityState(key, keepForgotten: false);
    return true;
  }

  /// Records that the pinned Quark at [hostAddress] failed its identity check.
  void recordIdentityMismatch(String hostAddress, {String? presentedId}) {
    final key = _hostKey(hostAddress);
    if (!_isSavedHostKey(key)) return;
    final value = presentedId ?? '';
    if (_identityMismatches.value[key] == value) return;
    _identityMismatches.value = {..._identityMismatches.value, key: value};
  }

  /// Clears any recorded identity mismatch for [hostAddress] after a
  /// subsequent check verified against the pin.
  void clearIdentityMismatch(String hostAddress) {
    final key = _hostKey(hostAddress);
    if (!_identityMismatches.value.containsKey(key)) return;
    _identityMismatches.value = {
      for (final e in _identityMismatches.value.entries)
        if (e.key != key) e.key: e.value,
    };
  }

  /// Records a verified [publicKeyBase64] presented by a forgotten Quark at
  /// [hostAddress], holding it for [confirmIdentity] (#4873).
  void recordPendingIdentity(String hostAddress, String publicKeyBase64) {
    if (decodeIdentityPublicKey(publicKeyBase64) == null) return;
    final key = _hostKey(hostAddress);
    if (!_isSavedHostKey(key) || !_forgottenIdentities.value.containsKey(key)) {
      return;
    }
    if (_pendingIdentities.value[key] == publicKeyBase64) return;
    _pendingIdentities.value = {
      ..._pendingIdentities.value,
      key: publicKeyBase64,
    };
  }

  /// Forgets the server identity pinned for [hostAddress] — for a Quark that
  /// was reset or reinstalled (#4873). The next different Quark ID it presents
  /// is refused and held in [pendingIdentityFor] until the user compares it
  /// and calls [confirmIdentity].
  Future<void> forgetIdentity(String hostAddress) async {
    final key = _hostKey(hostAddress);
    final pinned = pinnedIdentityFor(hostAddress);
    if (pinned != null) {
      _forgottenIdentities.value = {..._forgottenIdentities.value, key: pinned};
      await _persistForgottenIdentities();
    }
    await _setHostIdentityKey(hostAddress, null);
    await _dropIdentityState(key, keepForgotten: true);
  }

  /// Pins the identity a forgotten Quark at [hostAddress] presented, once the
  /// user has compared its Quark ID and trusted it (#4873). Does nothing when
  /// none is waiting.
  Future<void> confirmIdentity(String hostAddress) async {
    final key = _hostKey(hostAddress);
    final pending = _pendingIdentities.value[key];
    if (pending == null) return;
    await _setHostIdentityKey(hostAddress, pending);
    await _dropIdentityState(key, keepForgotten: false);
  }

  Future<void> _setHostIdentityKey(
    String hostAddress,
    String? publicKeyBase64,
  ) async {
    await _updateHosts(
      hostAddress,
      (h) => HostEntry(
        name: h.name,
        hostAddress: h.hostAddress,
        remoteAddress: h.remoteAddress,
        ownTailnet: h.ownTailnet,
        household: h.household,
        nodeName: h.nodeName,
        identityPublicKey: publicKeyBase64,
      ),
    );
    _identitiesVersion.value++;
  }

  Future<void> _dropIdentityState(
    String key, {
    bool keepForgotten = false,
  }) async {
    Map<String, String> without(Map<String, String> m) => {
      for (final e in m.entries)
        if (e.key != key) e.key: e.value,
    };
    if (_identityMismatches.value.containsKey(key)) {
      _identityMismatches.value = without(_identityMismatches.value);
    }
    if (_pendingIdentities.value.containsKey(key)) {
      _pendingIdentities.value = without(_pendingIdentities.value);
    }
    if (!keepForgotten && _forgottenIdentities.value.containsKey(key)) {
      _forgottenIdentities.value = without(_forgottenIdentities.value);
      await _persistForgottenIdentities();
    }
  }

  Future<void> _persistForgottenIdentities() async {
    await _prefs?.setString(
      _forgottenIdentitiesKey,
      jsonEncode(_forgottenIdentities.value),
    );
  }

  Future<void> _saveHosts() async {
    await _prefs?.setString(
      'hosts',
      jsonEncode(_hosts.map((e) => e.toJson()).toList()),
    );
    // A pin belongs to a saved address: removing a Quark, or moving it to a
    // new address, drops the pin and everything else recorded against it.
    final stale = {
      ..._certificates.value.keys,
      ..._certificateMismatches.value,
      ..._forgottenCertificates.value.keys,
      ..._pendingCertificates.value.keys,
    }.where((key) => !_isSavedCertificateKey(key)).toList();
    for (final key in stale) {
      await _dropCertificateKey(key);
    }
    final staleIdentities = {
      ..._identityMismatches.value.keys,
      ..._forgottenIdentities.value.keys,
      ..._pendingIdentities.value.keys,
    }.where((key) => !_isSavedHostKey(key)).toList();
    for (final key in staleIdentities) {
      await _dropIdentityState(key);
    }
    await _prefs?.setInt('activeHostIndex', _activeIndex);
    _publishActiveHost();
  }

  /// Saves [h] and makes it the active Quark.
  ///
  /// With [certificateSha256], from a connect QR code (#2345), its
  /// certificate is pinned before the Quark is published as active, so no
  /// request can reach it first and pin whatever it presents. See
  /// [pinCertificate].
  ///
  /// Ends demo mode, as [setActiveIndex] does.
  Future<void> addHost(HostEntry h, {String? certificateSha256}) async {
    if (demoMode.value) await setDemoMode(false);
    final entry = _normalizeHost(h);
    _hosts.add(entry);
    _activeIndex = _hosts.length - 1;
    final key = _certificateKeyOf(entry.hostAddress);
    final pin =
        key != null &&
        certificateSha256 != null &&
        !_certificates.value.containsKey(key) &&
        !_forgottenCertificates.value.containsKey(key);
    if (pin) {
      _certificates.value = {
        ..._certificates.value,
        key: certificateSha256.toLowerCase(),
      };
    }
    await _saveHosts();
    if (pin) await _persistCertificates();
  }

  Future<void> updateHost(int idx, HostEntry h) async {
    if (idx >= 0 && idx < _hosts.length) {
      final before = _hosts[idx];
      _hosts[idx] = _normalizeHost(h);
      _followDocumentDrafts(before, _hosts[idx]);
      await _saveHosts();
      _identitiesVersion.value++;
    }
  }

  /// Explicitly changes the saved Quark at [idx] to [hostAddress] with an
  /// optional newly verified [identityPublicKey] (#4873). Learned remote
  /// address, support info, and any prior identity re-pin state for the target
  /// address are cleared.
  Future<void> changeHostAddress(
    int idx, {
    required String hostAddress,
    String? identityPublicKey,
  }) async {
    if (idx < 0 || idx >= _hosts.length) return;
    final normalized = normalizeHostAddress(hostAddress);
    final nextKey = _hostKey(normalized);
    final validKey = decodeIdentityPublicKey(identityPublicKey) == null
        ? null
        : identityPublicKey;
    final before = _hosts[idx];
    _hosts[idx] = HostEntry(
      name: before.name,
      hostAddress: normalized,
      identityPublicKey: validKey,
    );
    _followDocumentDrafts(before, _hosts[idx]);
    await _dropIdentityState(nextKey);
    await _saveHosts();
    _identitiesVersion.value++;
  }

  /// Settles the unsaved document drafts of a saved Quark whose address was
  /// edited from [before]'s to [after]'s (#5390): they move with it when it is
  /// known to be the same Quark, and are erased when it may not be.
  void _followDocumentDrafts(HostEntry before, HostEntry after) {
    final from = before.hostAddress;
    final to = after.hostAddress;
    if (_hosts.any((h) => h.hostAddress == from)) return;
    final pin = before.identityPublicKey;
    final sameQuark =
        _hostKey(from) == _hostKey(to) ||
        (pin != null && pin == after.identityPublicKey);
    unawaited(
      sameQuark
          ? documentDraftStore.moveHost(from, to)
          : documentDraftStore.forgetHost(from),
    );
  }

  /// Moves every saved Quark at [from] to the address [to], along with what
  /// is kept for it: its session, username, accepted terms, welcome and
  /// cached theme color. A renamed Quark stops answering to its old `.local`
  /// name, and the app follows it (#2344).
  ///
  /// [updateHost] would not do: it publishes the new address before anything
  /// is stored under it, so [sessionTokenNotifier] reads null for a moment
  /// and the router sends the user to sign in. Here every store is re-keyed
  /// before the one publish at the end.
  Future<void> moveHost(String from, String to) async {
    final oldKey = _hostKey(from);
    final address = normalizeHostAddress(to);
    final newKey = _hostKey(address);
    final moving = [
      for (var i = 0; i < _hosts.length; i++)
        if (_hostKey(_hosts[i].hostAddress) == oldKey) i,
    ];
    if (oldKey == newKey || moving.isEmpty) return;
    final oldAddress = _hosts[moving.first].hostAddress;
    for (final i in moving) {
      _hosts[i] = HostEntry(
        name: _hosts[i].name,
        hostAddress: address,
        remoteAddress: _hosts[i].remoteAddress,
        ownTailnet: _hosts[i].ownTailnet,
        household: _hosts[i].household,
        nodeName: _hosts[i].nodeName,
        identityPublicKey: _hosts[i].identityPublicKey,
      );
    }
    // Not awaited, like the search index below; a read under the new address
    // waits its turn behind it.
    unawaited(documentDraftStore.moveHost(oldAddress, address));
    // Re-keyed with no await in between, so nothing reads a half-moved host.
    final token = _sessionTokens.remove(oldKey);
    if (token != null) _sessionTokens[newKey] = token;
    _markCookieSessions();
    final username = _usernames.remove(oldKey);
    if (username != null) _usernames[newKey] = username;
    final keyedAccounts = _keyedAccounts.remove(oldKey);
    if (keyedAccounts != null) _keyedAccounts[newKey] = keyedAccounts;
    final themeColor = _themeColors.remove(oldKey);
    if (themeColor != null) _themeColors[newKey] = themeColor;
    final personal = _personalSettings.remove(oldKey);
    if (personal != null) _personalSettings[newKey] = personal;
    final acceptedTerms = _acceptedTermsHosts.remove(oldKey);
    if (acceptedTerms) _acceptedTermsHosts.add(newKey);
    final ownerWelcome = _ownerWelcomeHosts.remove(oldKey);
    if (ownerWelcome) _ownerWelcomeHosts.add(newKey);
    if (_signInGreetingHost == oldKey) _signInGreetingHost = newKey;
    final forgottenIdentity = _forgottenIdentities.value[oldKey];
    if (forgottenIdentity != null) {
      _forgottenIdentities.value = {
        for (final e in _forgottenIdentities.value.entries)
          if (e.key != oldKey) e.key: e.value,
        newKey: forgottenIdentity,
      };
    }
    final pendingIdentity = _pendingIdentities.value[oldKey];
    if (pendingIdentity != null) {
      _pendingIdentities.value = {
        for (final e in _pendingIdentities.value.entries)
          if (e.key != oldKey) e.key: e.value,
        newKey: pendingIdentity,
      };
    }
    final identityMismatch = _identityMismatches.value[oldKey];
    if (identityMismatch != null) {
      _identityMismatches.value = {
        for (final e in _identityMismatches.value.entries)
          if (e.key != oldKey) e.key: e.value,
        newKey: identityMismatch,
      };
    }

    // As in [removeHost], storage is touched only for what was there.
    if (token != null) {
      await _persistSessionTokens();
      // Sealed for the old address (#2429); it fills again under the new one.
      // Not awaited: the move must not wait on the disk to be published.
      unawaited(chatSearchStorage?.forget(oldAddress));
      // So is what was kept for reading offline (#5430).
      unawaited(chatReadCacheStorage?.forgetHost(oldAddress));
      // And any private on-device chat message reminders (#5500) and collapsed
      // household areas (#5536).
      if (_prefs != null) {
        await ChatRemindersController.instance.forgetHost(oldAddress);
        await ChatCollapsedAreasStore.instance.forgetHost(oldAddress);
      }
    }
    if (username != null) {
      await _prefs?.setString(_usernamesKey, jsonEncode(_usernames));
    }
    if (keyedAccounts != null) await _persistKeyedAccounts();
    if (themeColor != null) await _persistThemeColors();
    if (personal != null) await _persistPersonalSettings();
    if (acceptedTerms) await _persistAcceptedTermsHosts();
    if (ownerWelcome) await _persistOwnerWelcomeHosts();
    if (forgottenIdentity != null) await _persistForgottenIdentities();
    await _saveHosts();
  }

  /// Ensures the host address has a scheme, defaulting bare hostnames to
  /// `https://`. See [normalizeHostAddress].
  HostEntry _normalizeHost(HostEntry h) {
    final normalized = normalizeHostAddress(h.hostAddress);
    if (normalized == h.hostAddress) return h;
    return HostEntry(
      name: h.name,
      hostAddress: normalized,
      remoteAddress: h.remoteAddress,
      ownTailnet: h.ownTailnet,
      household: h.household,
      nodeName: h.nodeName,
      identityPublicKey: h.identityPublicKey,
    );
  }

  Future<void> removeHost(int idx) async {
    if (idx >= 0 && idx < _hosts.length) {
      // Its photos and saved offline books go with it, whoever was signed in
      // (#4221, #4920).
      await PhotoDiskCache.forget(host: _hosts[idx].hostAddress);
      await bookOfflineStorage.forget(host: _hosts[idx].hostAddress);
      // Unsaved document drafts too, even once the session has expired, which
      // is when they are kept (#5390). Not awaited: the removal must not wait
      // on the disk.
      unawaited(documentDraftStore.forgetHost(_hosts[idx].hostAddress));
      if (_prefs case final prefs?) {
        await ReadingPlaceStore.clearScope(
          host: _hosts[idx].hostAddress,
          prefs: prefs,
        );
      }
      // Its cached biometric vault key and autofill ciphertext cache go too
      // (#3595, #3596).
      final hostUsername = _usernames[_hostKey(_hosts[idx].hostAddress)];
      await forgetVaultBiometricKey(
        host: _hosts[idx].hostAddress,
        username: hostUsername,
      );
      await forgetVaultAutofillCache(
        host: _hosts[idx].hostAddress,
        username: hostUsername,
      );
      await forgetVaultIntegrityPin(
        host: _hosts[idx].hostAddress,
        username: hostUsername,
      );
      await forgetVaultAutofillQuickType();
      // Forgetting a Quark forgets the session with it. Only touches storage
      // when there was actually a token — a host nobody signed into must not
      // drag the secure-storage plugin into the call.
      if (_sessionTokens.remove(_hostKey(_hosts[idx].hostAddress)) != null) {
        await _persistSessionTokens();
        await forgetSessionKeysForHost(_hosts[idx].hostAddress);
        // The chat messages saved for search, any queued offline sends and
        // the chat kept for reading offline go too (#2429, #3702, #5430). Not
        // awaited: the removal must not wait on disk.
        unawaited(chatSearchStorage?.forget(_hosts[idx].hostAddress));
        unawaited(chatOutboxStorage.forgetHost(_hosts[idx].hostAddress));
        unawaited(chatReadCacheStorage?.forgetHost(_hosts[idx].hostAddress));
        if (_prefs != null) {
          await ChatRemindersController.instance.forgetHost(
            _hosts[idx].hostAddress,
          );
          await ChatCollapsedAreasStore.instance.forgetHost(
            _hosts[idx].hostAddress,
          );
        }
      }
      if (_usernames.remove(_hostKey(_hosts[idx].hostAddress)) != null) {
        await _prefs?.setString(_usernamesKey, jsonEncode(_usernames));
      }
      if (_keyedAccounts.remove(_hostKey(_hosts[idx].hostAddress)) != null) {
        await _persistKeyedAccounts();
      }
      if (_ownerWelcomeHosts.remove(_hostKey(_hosts[idx].hostAddress))) {
        await _persistOwnerWelcomeHosts();
      }
      if (_themeColors.remove(_hostKey(_hosts[idx].hostAddress)) != null) {
        await _persistThemeColors();
      }
      if (_personalSettings.remove(_hostKey(_hosts[idx].hostAddress)) != null) {
        await _persistPersonalSettings();
      }
      _hosts.removeAt(idx);
      if (_activeIndex >= _hosts.length) {
        _activeIndex = _hosts.length - 1;
      }
      await _saveHosts();
    }
  }

  Future<void> setActiveIndex(int idx) async {
    if (idx >= 0 && idx < _hosts.length) {
      if (demoMode.value) await setDemoMode(false);
      _activeIndex = idx;
      // Clear cached file listings — they belong to the previous host.
      FileBrowserCache.instance.clear();
      await _prefs?.setInt('activeHostIndex', _activeIndex);
      _publishActiveHost();
    }
  }

  // The personal preferences' setters keep the value for this device and for
  // the current Quark and account, signed in or not (#1914).

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode.value = mode;
    if (demoMode.value) return;
    await _prefs?.setString(_themeModeKey, mode.name);
    await _savePersonalSetting(_themeModeKey, mode.name);
  }

  Future<void> setDocumentAutoSave(bool enabled) async {
    documentAutoSave.value = enabled;
    if (demoMode.value) return;
    await _prefs?.setBool(_documentAutoSaveKey, enabled);
    await _savePersonalSetting(_documentAutoSaveKey, enabled);
  }

  Future<void> setDocumentDarkPage(bool enabled) async {
    documentDarkPage.value = enabled;
    if (demoMode.value) return;
    await _prefs?.setBool(_documentDarkPageKey, enabled);
    await _savePersonalSetting(_documentDarkPageKey, enabled);
  }

  Future<void> setPhotoDownloadFormat(PhotoDownloadFormat format) async {
    photoDownloadFormat.value = format;
    if (demoMode.value) return;
    await _prefs?.setString(_photoDownloadFormatKey, format.name);
    await _savePersonalSetting(_photoDownloadFormatKey, format.name);
  }

  /// What a download of the Quark document, spreadsheet or presentation
  /// [name] is saved as (#5875): the format last picked on this device for
  /// that kind of file, or the best one. Null for a file that downloads as it
  /// is.
  CopyFormat? downloadFormatFor(String name) {
    final formats = CopyFormat.forDownload(name);
    if (formats.isEmpty) return null;
    final key = _downloadFormatKey(name);
    final picked = demoMode.value && _demoPrefs.containsKey(key)
        ? _demoPrefs[key] as String?
        : _prefs?.getString(key);
    return formats.firstWhere(
      (format) => format.name == picked,
      orElse: () => formats.first,
    );
  }

  /// Changes whenever [setDownloadFormat] remembers a format, for a Download
  /// label that names it (#6095).
  final ValueNotifier<int> downloadFormatRevision = ValueNotifier(0);

  /// Remembers [format] for every file of [name]'s kind on this device.
  Future<void> setDownloadFormat(String name, CopyFormat format) async {
    final key = _downloadFormatKey(name);
    if (demoMode.value) {
      _demoPrefs[key] = format.name;
    } else {
      await _prefs?.setString(key, format.name);
    }
    downloadFormatRevision.value++;
  }

  static String _downloadFormatKey(String name) =>
      '$_downloadFormatKeyPrefix${name.split('.').last.toLowerCase()}';

  Future<void> setRemoveDownloadLocation(bool enabled) async {
    removeDownloadLocation.value = enabled;
    if (demoMode.value) return;
    await _prefs?.setBool(_removeDownloadLocationKey, enabled);
    await _savePersonalSetting(_removeDownloadLocationKey, enabled);
  }

  Future<void> setRemoveDownloadCamera(bool enabled) async {
    removeDownloadCamera.value = enabled;
    if (demoMode.value) return;
    await _prefs?.setBool(_removeDownloadCameraKey, enabled);
    await _savePersonalSetting(_removeDownloadCameraKey, enabled);
  }

  Future<void> setHighContrast(bool enabled) async {
    highContrast.value = enabled;
    if (demoMode.value) return;
    await _prefs?.setBool(_highContrastKey, enabled);
  }

  /// Sets the photo map the account gets (#4277), as the Quark resolved it,
  /// and keeps it for the current Quark and account only. Unlike the other
  /// personal preferences it is never kept device-wide, so another account
  /// signing in here never starts on this one's tile server.
  Future<void> applyPhotoMap({
    required bool enabled,
    required PhotoMapTileSource tiles,
    required String customTileUrl,
  }) async {
    photoMapEnabled.value = enabled;
    photoMapTiles.value = tiles;
    photoMapCustomTileUrl.value = customTileUrl;
    if (demoMode.value) return;
    await _savePersonalSetting(_photoMapEnabledKey, enabled);
    await _savePersonalSetting(_photoMapTilesKey, tiles.name);
    await _savePersonalSetting(_photoMapCustomTileUrlKey, customTileUrl);
  }

  Future<void> setLeftHanded(bool enabled) async {
    leftHanded.value = enabled;
    if (demoMode.value) return;
    await _prefs?.setBool(_leftHandedKey, enabled);
  }

  /// Sets the music equalizer for the current Quark and account. Signed
  /// out it lasts until the app closes, and nothing is kept.
  Future<void> setMusicEqualizer(EqualizerSettings settings) async {
    musicEqualizer.value = settings;
    if (demoMode.value) return;
    await _savePersonalSetting(_musicEqualizerKey, settings.toJson());
  }

  Future<void> setReplayGainMode(ReplayGainMode mode) async {
    replayGainMode.value = mode;
    if (demoMode.value) return;
    await _prefs?.setString(_replayGainModeKey, mode.name);
  }

  /// Plays long audio on this device at [speed], kept within 0.5 to 3.
  Future<void> setLongAudioSpeed(double speed) async {
    longAudioSpeed.value = clampLongAudioSpeed(speed);
    if (demoMode.value) return;
    await _prefs?.setDouble(_longAudioSpeedKey, longAudioSpeed.value);
  }

  /// Plays music on this device at [volume], kept within 0 to 1.
  Future<void> setMusicVolume(double volume) async {
    musicVolume.value = clampMusicVolume(volume);
    if (demoMode.value) return;
    await _prefs?.setDouble(_musicVolumeKey, musicVolume.value);
  }

  /// Plays chat's voice messages on this device at [speed], one of
  /// [chatVoiceSpeeds].
  Future<void> setChatVoiceSpeed(double speed) async {
    chatVoiceSpeed.value = speed;
    if (demoMode.value) return;
    await _prefs?.setDouble(_chatVoiceSpeedKey, speed);
  }

  /// Speaks books aloud on this device at [speed], kept within 0.5 to 3
  /// (#4912).
  Future<void> setReadAloudSpeed(double speed) async {
    readAloudSpeed.value = ReadAloudConfig.clampSpeed(speed);
    if (demoMode.value) return;
    await _prefs?.setDouble(_readAloudSpeedKey, readAloudSpeed.value);
  }

  String? get _storedReadAloudVoices =>
      demoMode.value && _demoPrefs.containsKey(_readAloudVoicesKey)
      ? _demoPrefs[_readAloudVoicesKey] as String?
      : _prefs?.getString(_readAloudVoicesKey);

  /// The device-local Read Aloud voice identifier remembered for primary
  /// [language] (such as `en` or `fr`), or null when none was saved (#4912).
  String? readAloudVoiceForLanguage(String language) {
    final key = language.trim().toLowerCase();
    if (key.isEmpty) return null;
    final raw = _storedReadAloudVoices;
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final value = decoded[key];
        return value is String && value.isNotEmpty ? value : null;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  /// Remembers [voiceId] for primary [language] on this device; null forgets
  /// the saved voice for [language] (#4912).
  Future<void> setReadAloudVoiceForLanguage(
    String language,
    String? voiceId,
  ) async {
    final key = language.trim().toLowerCase();
    if (key.isEmpty) return;
    final map = <String, String>{};
    final raw = _storedReadAloudVoices;
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            if (entry.key is String && entry.value is String) {
              map[entry.key as String] = entry.value as String;
            }
          }
        }
      } on FormatException {
        // Start fresh if the preference string was corrupted.
      }
    }
    if (voiceId == null || voiceId.isEmpty) {
      map.remove(key);
    } else {
      map[key] = voiceId;
    }
    final encoded = jsonEncode(map);
    if (demoMode.value) {
      _demoPrefs[_readAloudVoicesKey] = encoded;
      return;
    }
    await _prefs?.setString(_readAloudVoicesKey, encoded);
  }

  /// How the current Quark and account like their books to look (#4853), or
  /// null before they have picked anything, when a book follows the device's
  /// text size. Kept on this device in the account's personal slot, so each
  /// person on a shared device has their own, and never sent to the Quark.
  /// Without a signed-in account they are this device's.
  ReaderSettings? get readerSettings {
    final host = activeHost;
    final user = username;
    final stored = demoMode.value
        ? _demoPrefs[_readerSettingsKey]
        : host == null || user == null
        ? _prefs?.getString(_readerSettingsKey)
        : _personalSettings[_hostKey(host)]?[user]?[_readerSettingsKey];
    try {
      final json = stored is String ? jsonDecode(stored) : stored;
      return json is Map ? ReaderSettings.fromJson(json.cast()) : null;
    } on FormatException {
      return null;
    }
  }

  /// Keeps [settings] as [readerSettings]; null forgets them, so books follow
  /// the device's text size again.
  Future<void> setReaderSettings(ReaderSettings? settings) async {
    final json = settings?.toJson();
    if (demoMode.value) {
      if (json == null) {
        _demoPrefs.remove(_readerSettingsKey);
      } else {
        _demoPrefs[_readerSettingsKey] = json;
      }
      return;
    }
    final host = activeHost;
    final user = username;
    if (host == null || user == null) {
      await (json == null
          ? _prefs?.remove(_readerSettingsKey)
          : _prefs?.setString(_readerSettingsKey, jsonEncode(json)));
      return;
    }
    final slot = (_personalSettings[_hostKey(host)] ??= {})[user] ??= {};
    if (json == null) {
      if (slot.remove(_readerSettingsKey) == null) return;
    } else {
      slot[_readerSettingsKey] = json;
    }
    await _persistPersonalSettings();
  }

  /// How PDFs are shown on this device in [orientation] (#4903, #4904): the
  /// mode, the fit, and whether the cover stands alone (kept apart for upright
  /// and sideways), plus page color and margin trimming (shared across
  /// orientations). Before anything is picked, the defaults.
  PdfViewSettings pdfViewSettings(Orientation orientation) {
    final stored = _storedPdfViewSettings;
    final entry = stored[orientation.name];
    final merged = <String, Object?>{
      if (entry is Map) ...entry.cast<String, Object?>(),
      if (stored.containsKey('pageColor')) 'pageColor': stored['pageColor'],
      if (stored.containsKey('trimMargins'))
        'trimMargins': stored['trimMargins'],
    };
    return merged.isEmpty
        ? const PdfViewSettings()
        : PdfViewSettings.fromJson(merged);
  }

  /// Keeps [settings] as the [pdfViewSettings] for [orientation], sharing
  /// page color and margin trimming across orientations.
  Future<void> setPdfViewSettings(
    Orientation orientation,
    PdfViewSettings settings,
  ) async {
    final stored = _storedPdfViewSettings
      ..[orientation.name] = settings.toJson()
      ..['pageColor'] = settings.pageColor.name
      ..['trimMargins'] = settings.trimMargins;
    final encoded = jsonEncode(stored);
    if (demoMode.value) {
      _demoPrefs[_pdfViewSettingsKey] = encoded;
      return;
    }
    await _prefs?.setString(_pdfViewSettingsKey, encoded);
  }

  Map<String, Object?> get _storedPdfViewSettings {
    try {
      final raw = demoMode.value && _demoPrefs.containsKey(_pdfViewSettingsKey)
          ? _demoPrefs[_pdfViewSettingsKey] as String?
          : _prefs?.getString(_pdfViewSettingsKey);
      final json = jsonDecode(raw ?? '{}');
      return json is Map ? json.cast() : {};
    } on FormatException {
      return {};
    }
  }

  /// Whether the current Quark and account have already seen the book reader's
  /// first-time tap tips (#4916). Kept on this device beside [readerSettings]
  /// in the account's personal slot and never sent to the Quark; device-wide
  /// when no account is signed in.
  bool get readerTipsSeen => _deviceReaderFlag(_readerTipsSeenKey);

  /// Records whether the book reader's first-time tap tips have been seen on
  /// this device.
  Future<void> setReaderTipsSeen(bool seen) =>
      _setDeviceReaderFlag(_readerTipsSeenKey, seen);

  /// Whether the current Quark and account have already seen the PDF viewer's
  /// first-time reading tips (#4916). Kept on this device beside
  /// [readerSettings] and never sent to the Quark.
  bool get pdfReaderTipsSeen => _deviceReaderFlag(_pdfReaderTipsSeenKey);

  /// Records whether the PDF viewer's first-time reading tips have been seen
  /// on this device.
  Future<void> setPdfReaderTipsSeen(bool seen) =>
      _setDeviceReaderFlag(_pdfReaderTipsSeenKey, seen);

  bool _deviceReaderFlag(String key) {
    if (demoMode.value) return _demoPrefs[key] == true;
    final host = activeHost;
    final user = username;
    final stored = host == null || user == null
        ? _prefs?.getBool(key)
        : _personalSettings[_hostKey(host)]?[user]?[key];
    return stored == true;
  }

  Future<void> _setDeviceReaderFlag(String key, bool value) async {
    if (demoMode.value) {
      if (value) {
        _demoPrefs[key] = true;
      } else {
        _demoPrefs.remove(key);
      }
      return;
    }
    final host = activeHost;
    final user = username;
    if (host == null || user == null) {
      await (value ? _prefs?.setBool(key, true) : _prefs?.remove(key));
      return;
    }
    final slot = (_personalSettings[_hostKey(host)] ??= {})[user] ??= {};
    if (!value) {
      if (slot.remove(key) == null) return;
    } else {
      slot[key] = true;
    }
    await _persistPersonalSettings();
  }

  /// The cached margin trim measured on this device for [bookKey] (#4904), or
  /// null if this PDF has not been measured yet.
  PdfMarginTrim? pdfMarginTrim(String bookKey) =>
      PdfMarginTrim.fromJson(_storedPdfMarginTrims[bookKey]);

  /// Keeps [trim] as the cached margin trim for [bookKey] on this device,
  /// evicting the oldest entries past [BookReaderConfig.maxCachedPdfMarginTrims].
  Future<void> setPdfMarginTrim(String bookKey, PdfMarginTrim trim) async {
    final stored = _storedPdfMarginTrims
      ..remove(bookKey)
      ..[bookKey] = trim.toJson();
    while (stored.length > BookReaderConfig.maxCachedPdfMarginTrims) {
      stored.remove(stored.keys.first);
    }
    final encoded = jsonEncode(stored);
    if (demoMode.value) {
      _demoPrefs[_pdfMarginTrimsKey] = encoded;
      return;
    }
    await _prefs?.setString(_pdfMarginTrimsKey, encoded);
  }

  Map<String, Object?> get _storedPdfMarginTrims {
    try {
      final raw = demoMode.value && _demoPrefs.containsKey(_pdfMarginTrimsKey)
          ? _demoPrefs[_pdfMarginTrimsKey] as String?
          : _prefs?.getString(_pdfMarginTrimsKey);
      final json = jsonDecode(raw ?? '{}');
      return json is Map ? Map<String, Object?>.of(json.cast()) : {};
    } on FormatException {
      return {};
    }
  }

  /// [speed] within the 0.5 to 3 long audio plays at.
  static double clampLongAudioSpeed(double speed) =>
      speed.isFinite ? speed.clamp(0.5, 3.0) : 1.0;

  /// [volume] within the 0 to 1 the music player plays at.
  static double clampMusicVolume(double volume) =>
      volume.isFinite ? volume.clamp(0.0, 1.0) : 1.0;

  /// Keeps up to [bytes] of photo previews on this device, trimming what is
  /// there now when it holds more.
  Future<void> setPhotoPreviewCacheBytes(int bytes) async {
    photoPreviewCacheBytes.value = bytes;
    if (demoMode.value) return;
    await _prefs?.setInt(_photoPreviewCacheBytesKey, bytes);
    await PhotoDiskCache.trimPreviews();
  }

  /// Sets the view a bare `/calendar` opens on and persists it (#2521).
  /// Null goes back to the screen's own choice.
  Future<void> setDefaultCalendarView(CalendarView? view) async {
    defaultCalendarView.value = view;
    if (demoMode.value) return;
    if (view == null) {
      await _prefs?.remove(_defaultCalendarViewKey);
    } else {
      await _prefs?.setString(_defaultCalendarViewKey, view.slug);
    }
  }

  /// Turns [demoMode] on or off and persists that flag, so the app reopens in
  /// it. Everything that follows the active Quark moves with it, and exiting
  /// puts back the settings held before entering.
  Future<void> setDemoMode(bool enabled) async {
    if (demoMode.value != enabled) {
      if (enabled) {
        _preDemoSnapshot = _DemoSettingsSnapshot.capture(this);
        _demoPrefs.clear();
        demoMode.value = true;
        isAdmin.value = false;
        userId.value = null;
        avatarUpdatedAt.value = null;
        shortRecoveryPhrase.value = false;
        featureFlags.value = const [];
        FileBrowserCache.instance.clear();
        _publishActiveHost();
      } else {
        final snapshot = _preDemoSnapshot;
        _preDemoSnapshot = null;
        _demoPrefs.clear();
        demoMode.value = false;
        FileBrowserCache.instance.clear();
        if (snapshot != null &&
            snapshot.host == activeHost &&
            snapshot.username == username) {
          snapshot.restore(this);
          _publishActiveHost(restoredFromDemo: true);
        } else {
          if (snapshot != null) {
            snapshot.restoreDevice(this);
          } else {
            _restoreDeviceSettings();
          }
          isAdmin.value = false;
          userId.value = null;
          avatarUpdatedAt.value = null;
          shortRecoveryPhrase.value = false;
          featureFlags.value = const [];
          _publishActiveHost();
        }
      }
    }
    await _prefs?.setBool(_demoModeKey, enabled);
  }

  /// Sets whether the drawer's "More apps" section is expanded on this device
  /// and persists it (#4662).
  Future<void> setDrawerMoreAppsExpanded(bool expanded) async {
    if (drawerMoreAppsExpanded.value != expanded) {
      drawerMoreAppsExpanded.value = expanded;
    }
    if (demoMode.value) return;
    await _prefs?.setBool(_drawerMoreAppsExpandedKey, expanded);
  }

  /// Sets the photo grid's sort field and order and persists both (#2509).
  Future<void> setPhotoSort(PhotoSortField field, PhotoSortOrder order) async {
    photoSortField.value = field;
    photoSortOrder.value = order;
    if (demoMode.value) return;
    await _prefs?.setString(_photoSortFieldKey, field.apiValue);
    await _prefs?.setString(_photoSortOrderKey, order.apiValue);
  }

  /// Turns folding bursts and RAW+JPEG pairs into one tile on or off, and
  /// persists it (#4184).
  Future<void> setStackPhotos(bool enabled) async {
    stackPhotos.value = enabled;
    if (demoMode.value) return;
    await _prefs?.setBool(_stackPhotosKey, enabled);
  }

  /// The [customOrderAlbums] entry for [albumId] on the active Quark and
  /// account.
  String _customOrderKey(int albumId) => '$activeHost\t$username\t$albumId';

  /// Whether the album [albumId] on the active Quark shows in its custom
  /// order (#4194).
  bool albumInCustomOrder(int albumId) =>
      customOrderAlbums.value.contains(_customOrderKey(albumId));

  /// Shows the album [albumId] on the active Quark in its custom order, or
  /// in the grid's sort again, and persists the choice (#4194).
  Future<void> setAlbumCustomOrder(int albumId, bool custom) async {
    final key = _customOrderKey(albumId);
    customOrderAlbums.value = custom
        ? {...customOrderAlbums.value, key}
        : customOrderAlbums.value.difference({key});
    if (demoMode.value) return;
    await _prefs?.setStringList(
      _customOrderAlbumsKey,
      customOrderAlbums.value.toList(),
    );
  }

  /// Shows the stack [stackId] as separate photos from now on (#4184).
  Future<void> unstackPhotos(String stackId) async {
    unstackedPhotoStacks.value = {...unstackedPhotoStacks.value, stackId};
    if (demoMode.value) return;
    await _prefs?.setStringList(
      _unstackedPhotoStacksKey,
      unstackedPhotoStacks.value.toList(),
    );
  }

  /// Shows [photoId] on the tile of the stack [stackId] (#4184).
  Future<void> setPhotoStackPick(String stackId, String photoId) async {
    photoStackPicks.value = {...photoStackPicks.value, stackId: photoId};
    if (demoMode.value) return;
    await _prefs?.setStringList(_photoStackPicksKey, [
      for (final MapEntry(:key, :value) in photoStackPicks.value.entries)
        '$key\t$value',
    ]);
  }

  /// Shows or hides one of the Files list's columns and persists the choice
  /// (#1566).
  Future<void> setFileListColumnVisible(
    FileListColumn column,
    bool visible,
  ) async {
    final columns = visible
        ? {...fileListColumns.value, column}
        : fileListColumns.value.difference({column});
    fileListColumns.value = columns;
    if (demoMode.value) return;
    await _prefs?.setStringList(
      _fileListColumnsKey,
      columns.map((shown) => shown.name).toList(),
    );
  }

  /// Persists the Files page's view mode (#3242).
  Future<void> setFileBrowserViewMode(FileBrowserViewMode mode) async {
    fileBrowserViewMode.value = mode;
    if (demoMode.value) return;
    await _prefs?.setString(_fileBrowserViewModeKey, mode.id);
  }

  /// The serial of the device the user last chose in the upload picker —
  /// `''` for built-in storage — or null before any choice (#3192).
  String? get lastUploadSerial =>
      demoMode.value && _demoPrefs.containsKey(_lastUploadSerialKey)
      ? _demoPrefs[_lastUploadSerialKey] as String?
      : _prefs?.getString(_lastUploadSerialKey);

  /// Persists [serial] as the device the user last chose to upload to.
  Future<void> setLastUploadSerial(String serial) async {
    if (demoMode.value) {
      _demoPrefs[_lastUploadSerialKey] = serial;
      return;
    }
    await _prefs?.setString(_lastUploadSerialKey, serial);
  }

  /// Sets the order of the Photos sidebar's albums and persists it (#2510).
  Future<void> setAlbumSort(AlbumSort sort) async {
    albumSort.value = sort;
    if (demoMode.value) return;
    await _prefs?.setString(_albumSortKey, sort.id);
  }

  /// Records acceptance of the Terms and Conditions for the current
  /// [activeHost] and persists it.
  ///
  /// Acceptance is per-Quark: connecting to a backend the user hasn't accepted
  /// terms for shows the terms page again (#1623). With no host configured
  /// there is nothing to attribute the acceptance to — the router's gate lets
  /// that state through anyway, so this is no-op.
  Future<void> acceptTerms() async {
    if (demoMode.value) return;
    final host = activeHost;
    if (host == null) return;
    _acceptedTermsHosts.add(_hostKey(host));
    await _persistAcceptedTermsHosts();
    _publishActiveHost();
  }

  Future<void> _persistOwnerWelcomeHosts() async {
    if (demoMode.value) return;
    await _prefs?.setStringList(
      _ownerWelcomeHostsKey,
      _ownerWelcomeHosts.toList(),
    );
  }

  /// Marks the current [activeHost] as owing its new owner the welcome card,
  /// and persists it so the card survives a reload until
  /// [dismissFilesWelcome]. Called when first-run setup finishes (#2022).
  Future<void> welcomeNewOwner() async {
    if (demoMode.value) return;
    final host = activeHost;
    if (host == null) return;
    _ownerWelcomeHosts.add(_hostKey(host));
    _publishActiveHost();
    signIns.value++;
    await _persistOwnerWelcomeHosts();
  }

  /// Marks an explicit sign-in on the current [activeHost], so Files says
  /// "welcome back" once. Not persisted: a reload forgets it (#2022).
  void greetSignIn() {
    if (demoMode.value) return;
    final host = activeHost;
    if (host == null) return;
    _signInGreetingHost = _hostKey(host);
    _publishActiveHost();
    signIns.value++;
  }

  /// Dismisses whatever [filesWelcome] shows for the current [activeHost].
  /// An owner's card stays dismissed across reloads.
  Future<void> dismissFilesWelcome() async {
    if (demoMode.value) return;
    final host = activeHost;
    if (host == null) return;
    if (_signInGreetingHost == _hostKey(host)) _signInGreetingHost = null;
    final wasOwner = _ownerWelcomeHosts.remove(_hostKey(host));
    _publishActiveHost();
    if (wasOwner) await _persistOwnerWelcomeHosts();
  }

  /// Auto-refresh interval in seconds. 0 = disabled. See [refreshInterval].
  int get refreshIntervalSeconds => refreshInterval.value;

  Future<void> setRefreshIntervalSeconds(int seconds) async {
    refreshInterval.value = seconds;
    if (demoMode.value) return;
    await _prefs?.setInt(_refreshIntervalKey, seconds);
    await _savePersonalSetting(_refreshIntervalKey, seconds);
  }
}

/// Captures the user's in-memory settings right before entering offline demo
/// mode so exiting restores them without touching persistent preferences
/// (#6034).
class _DemoSettingsSnapshot {
  _DemoSettingsSnapshot.capture(AppSettings s)
    : host = s.activeHost,
      username = s.username,
      highContrast = s.highContrast.value,
      leftHanded = s.leftHanded.value,
      replayGainMode = s.replayGainMode.value,
      longAudioSpeed = s.longAudioSpeed.value,
      musicVolume = s.musicVolume.value,
      chatVoiceSpeed = s.chatVoiceSpeed.value,
      readAloudSpeed = s.readAloudSpeed.value,
      photoPreviewCacheBytes = s.photoPreviewCacheBytes.value,
      defaultCalendarView = s.defaultCalendarView.value,
      photoSortField = s.photoSortField.value,
      photoSortOrder = s.photoSortOrder.value,
      stackPhotos = s.stackPhotos.value,
      unstackedPhotoStacks = Set<String>.unmodifiable(
        s.unstackedPhotoStacks.value,
      ),
      customOrderAlbums = Set<String>.unmodifiable(s.customOrderAlbums.value),
      photoStackPicks = Map<String, String>.unmodifiable(
        s.photoStackPicks.value,
      ),
      albumSort = s.albumSort.value,
      fileListColumns = Set<FileListColumn>.unmodifiable(
        s.fileListColumns.value,
      ),
      drawerMoreAppsExpanded = s.drawerMoreAppsExpanded.value,
      fileBrowserViewMode = s.fileBrowserViewMode.value,
      themeMode = s.themeMode.value,
      refreshInterval = s.refreshInterval.value,
      documentAutoSave = s.documentAutoSave.value,
      documentDarkPage = s.documentDarkPage.value,
      photoDownloadFormat = s.photoDownloadFormat.value,
      removeDownloadLocation = s.removeDownloadLocation.value,
      removeDownloadCamera = s.removeDownloadCamera.value,
      photoMapEnabled = s.photoMapEnabled.value,
      photoMapTiles = s.photoMapTiles.value,
      photoMapCustomTileUrl = s.photoMapCustomTileUrl.value,
      musicEqualizer = s.musicEqualizer.value,
      drawerOrder = List<String>.unmodifiable(s.drawerOrder.value),
      landingApp = s.landingApp.value,
      pinnedApps = List<String>.unmodifiable(s.pinnedApps.value),
      quarkThemeColor = s._quarkThemeColor.value,
      userThemeColor = s._userThemeColor.value,
      themeColor = s.themeColor.value,
      isAdmin = s.isAdmin.value,
      apps = switch (s.apps.value) {
        null => null,
        final granted => Set<String>.unmodifiable(granted),
      },
      grantableApps = Set<String>.unmodifiable(s._grantableApps),
      userId = s.userId.value,
      avatarUpdatedAt = s.avatarUpdatedAt.value,
      shortRecoveryPhrase = s.shortRecoveryPhrase.value,
      featureFlags = List<FeatureFlag>.unmodifiable(s.featureFlags.value);

  final String? host;
  final String? username;
  final bool highContrast;
  final bool leftHanded;
  final ReplayGainMode replayGainMode;
  final double longAudioSpeed;
  final double musicVolume;
  final double chatVoiceSpeed;
  final double readAloudSpeed;
  final int photoPreviewCacheBytes;
  final CalendarView? defaultCalendarView;
  final PhotoSortField photoSortField;
  final PhotoSortOrder photoSortOrder;
  final bool stackPhotos;
  final Set<String> unstackedPhotoStacks;
  final Set<String> customOrderAlbums;
  final Map<String, String> photoStackPicks;
  final AlbumSort albumSort;
  final Set<FileListColumn> fileListColumns;
  final bool drawerMoreAppsExpanded;
  final FileBrowserViewMode fileBrowserViewMode;
  final ThemeMode themeMode;
  final int refreshInterval;
  final bool documentAutoSave;
  final bool documentDarkPage;
  final PhotoDownloadFormat photoDownloadFormat;
  final bool removeDownloadLocation;
  final bool removeDownloadCamera;
  final bool photoMapEnabled;
  final PhotoMapTileSource photoMapTiles;
  final String photoMapCustomTileUrl;
  final EqualizerSettings musicEqualizer;
  final List<String> drawerOrder;
  final String? landingApp;
  final List<String> pinnedApps;
  final String? quarkThemeColor;
  final String? userThemeColor;
  final QuarkThemeColor themeColor;
  final bool isAdmin;
  final Set<String>? apps;
  final Set<String> grantableApps;
  final int? userId;
  final int? avatarUpdatedAt;
  final bool shortRecoveryPhrase;
  final List<FeatureFlag> featureFlags;

  void restoreDevice(AppSettings s) {
    s.highContrast.value = highContrast;
    s.leftHanded.value = leftHanded;
    s.replayGainMode.value = replayGainMode;
    s.longAudioSpeed.value = longAudioSpeed;
    s.musicVolume.value = musicVolume;
    s.chatVoiceSpeed.value = chatVoiceSpeed;
    s.readAloudSpeed.value = readAloudSpeed;
    s.photoPreviewCacheBytes.value = photoPreviewCacheBytes;
    s.defaultCalendarView.value = defaultCalendarView;
    s.photoSortField.value = photoSortField;
    s.photoSortOrder.value = photoSortOrder;
    s.stackPhotos.value = stackPhotos;
    s.unstackedPhotoStacks.value = unstackedPhotoStacks;
    s.customOrderAlbums.value = customOrderAlbums;
    s.photoStackPicks.value = photoStackPicks;
    s.albumSort.value = albumSort;
    s.fileListColumns.value = fileListColumns;
    s.drawerMoreAppsExpanded.value = drawerMoreAppsExpanded;
    s.fileBrowserViewMode.value = fileBrowserViewMode;
  }

  void restore(AppSettings s) {
    restoreDevice(s);
    s.themeMode.value = themeMode;
    s.refreshInterval.value = refreshInterval;
    s.documentAutoSave.value = documentAutoSave;
    s.documentDarkPage.value = documentDarkPage;
    s.photoDownloadFormat.value = photoDownloadFormat;
    s.removeDownloadLocation.value = removeDownloadLocation;
    s.removeDownloadCamera.value = removeDownloadCamera;
    s.photoMapEnabled.value = photoMapEnabled;
    s.photoMapTiles.value = photoMapTiles;
    s.photoMapCustomTileUrl.value = photoMapCustomTileUrl;
    s.musicEqualizer.value = musicEqualizer;
    s.drawerOrder.value = drawerOrder;
    s.landingApp.value = landingApp;
    s.pinnedApps.value = pinnedApps;
    s._quarkThemeColor.value = quarkThemeColor;
    s._userThemeColor.value = userThemeColor;
    s.themeColor.value = themeColor;
    s.isAdmin.value = isAdmin;
    s._grantableApps = grantableApps;
    s.apps.value = apps;
    s.userId.value = userId;
    s.avatarUpdatedAt.value = avatarUpdatedAt;
    s.shortRecoveryPhrase.value = shortRecoveryPhrase;
    s.featureFlags.value = featureFlags;
  }
}
