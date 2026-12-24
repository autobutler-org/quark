// cspell:ignore opds OPDS KOReader Kobo PocketBook
import 'package:flutter/foundation.dart';
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/opds_setup_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/relative_time.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Coordinates the **Reading apps & e-readers** section in Settings > Account
/// (#4921): listing active `books:opds` device passwords, loading catalog
/// addresses and setup steps, minting one-time passwords, and revoking devices.
///
/// Service calls arrive as injectable function parameters defaulting to
/// [OpdsSetupService], so unit tests pass fakes without a mocking library.
class OpdsSetupController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller backed by [OpdsSetupService] unless overridden.
  OpdsSetupController({
    Future<List<OpdsDevicePassword>> Function() list = OpdsSetupService.list,
    Future<OpdsSetupInfo> Function() getInfo = OpdsSetupService.getInfo,
    Future<OpdsCreatedDevicePassword> Function({
          required String label,
          required String password,
        })
        create =
        OpdsSetupService.create,
    Future<void> Function(int id) revoke = OpdsSetupService.revoke,
    String? Function()? currentUsername,
    String? Function()? fallbackBaseUrl,
  }) : _list = list,
       _getInfo = getInfo,
       _create = create,
       _revoke = revoke,
       _currentUsername =
           currentUsername ?? (() => AppSettings.instance.username),
       _fallbackBaseUrl = fallbackBaseUrl ?? (() => activeBaseUrl);

  final Future<List<OpdsDevicePassword>> Function() _list;
  final Future<OpdsSetupInfo> Function() _getInfo;
  final Future<OpdsCreatedDevicePassword> Function({
    required String label,
    required String password,
  })
  _create;
  final Future<void> Function(int id) _revoke;
  final String? Function() _currentUsername;
  final String? Function() _fallbackBaseUrl;

  List<OpdsDevicePassword> _devices = const [];
  OpdsSetupInfo? _info;
  OpdsCreatedDevicePassword? _created;
  bool _isLoading = false;
  bool _isWorking = false;
  String? _error;
  String? _dialogError;

  /// Active `books:opds` device passwords for the signed-in account.
  List<OpdsDevicePassword> get devices => _devices;

  /// Latest OPDS catalog addresses and setup guides from `/api/v0/opds/info`.
  OpdsSetupInfo? get info => _info;

  /// Newly created one-time credential waiting to be dismissed from the reveal
  /// dialog, or null.
  OpdsCreatedDevicePassword? get created => _created;

  /// Whether the list is currently being loaded.
  bool get isLoading => _isLoading;

  /// Whether a create or revoke request is in flight.
  bool get isWorking => _isWorking;

  /// User-facing error for the main card (load or revoke failure), or null.
  String? get error => _error;

  /// User-facing error for the add-device dialog, or null.
  String? get dialogError => _dialogError;

  /// Fallback guides shown if `/api/v0/opds/info` has not loaded yet.
  static const List<OpdsGuideItem> fallbackGuides = [
    OpdsGuideItem(
      client: 'KOReader',
      steps:
          'Open the top menu, choose Search, then OPDS catalog, tap +, and '
          'enter Quark as the name along with the catalog address, your '
          'username, and your reading app password. You can type the password '
          'in lowercase without dashes.',
    ),
    OpdsGuideItem(
      client: 'Moon+ Reader',
      steps:
          'Open Net Library, tap Add new catalog, enter the catalog address, '
          'your username, and your reading app password, and turn on Trust '
          'self-signed SSL if you are on home Wi-Fi.',
    ),
    OpdsGuideItem(
      client: 'Kobo',
      steps:
          "Kobo's built-in reader does not support OPDS catalogs on its own. "
          'Install KOReader on your Kobo, then open the top menu, choose '
          'Search, then OPDS catalog, tap +, and enter the catalog address, '
          'your username, and your reading app password.',
    ),
    OpdsGuideItem(
      client: 'PocketBook, iPhone, and iPad apps',
      steps:
          'Open your reading app, add an OPDS catalog or network library, and '
          'enter the catalog address, your username, and your reading app '
          'password. You can type the password in lowercase without dashes.',
    ),
  ];

  /// Fallback TLS compatibility note when `/api/v0/opds/info` is unavailable.
  static const String fallbackTlsNote =
      "KOReader and Moon+ Reader work with Quark's home certificate right "
      'away. Reading apps on iPhone or iPad and some stock PocketBook readers '
      'need a trusted certificate (such as Remote access or a custom '
      'certificate).';

  /// Loads active reading app passwords and setup info.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      final devicesFuture = _list();
      final infoFuture = _tryLoadInfo();
      _devices = await devicesFuture;
      final fetchedInfo = await infoFuture;
      if (fetchedInfo != null) _info = fetchedInfo;
      _error = null;
    } catch (error) {
      _error = Errors.message(error, 'load your reading apps');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Clears transient dialog error and one-time created password.
  void clearDialogState() {
    _dialogError = null;
    _created = null;
    notifyListeners();
  }

  /// Mints a new reading app password for [label] after confirming [password].
  /// Returns true when created (populating [created]).
  Future<bool> createDevice({
    required String label,
    required String password,
  }) async {
    if (_isWorking) return false;
    _isWorking = true;
    _dialogError = null;
    notifyListeners();
    try {
      final created = await _create(label: label, password: password);
      _created = created;
      _error = null;
      _info ??= await _tryLoadInfo();
      try {
        _devices = await _list();
      } catch (_) {
        _devices = [created.device, ..._devices];
      }
      return true;
    } catch (error) {
      _dialogError = Errors.message(error, 'create a reading app password');
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }

  /// Revokes the reading app password with [id] and reloads the list.
  Future<bool> revokeDevice(int id) async {
    if (_isWorking) return false;
    _isWorking = true;
    _error = null;
    notifyListeners();
    try {
      await _revoke(id);
      _devices = await _list();
      return true;
    } catch (error) {
      _error = Errors.message(error, 'remove that reading app');
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }

  /// Maps active [devices] into package widget display items.
  List<OpdsDeviceItem> toDeviceItems() => [
    for (final d in _devices)
      OpdsDeviceItem(
        id: d.id.toString(),
        label: d.label,
        prefix: d.prefix,
        createdLabel: formatRelative(d.createdAt),
        lastUsedLabel: d.lastUsedAt == null
            ? 'Never used'
            : 'Last used ${formatRelative(d.lastUsedAt!)}',
      ),
  ];

  /// Maps loaded setup info (and optional one-time [created] password) into
  /// the value type rendered by [OpdsSetupRevealDialog].
  OpdsCreatedCredential toRevealCredential({bool includePassword = true}) {
    final info = _info;
    final addresses = <OpdsAddressItem>[
      if (info != null)
        for (final a in info.addresses)
          OpdsAddressItem(kind: a.kind, label: a.label, url: a.url),
    ];
    if (addresses.isEmpty) {
      final base = _fallbackBaseUrl()?.trim() ?? '';
      if (base.isNotEmpty) {
        final trimmed = base.endsWith('/')
            ? base.substring(0, base.length - 1)
            : base;
        addresses.add(
          OpdsAddressItem(
            kind: 'local',
            label: 'Home Wi-Fi',
            url: '$trimmed/opds',
          ),
        );
      }
    }
    final guides = info != null && info.guides.isNotEmpty
        ? [
            for (final g in info.guides)
              OpdsGuideItem(client: g.client, steps: g.steps),
          ]
        : fallbackGuides;
    final username = (info?.username.isNotEmpty ?? false)
        ? info!.username
        : (_currentUsername() ?? '');
    final tlsNote = (info?.tlsNote.isNotEmpty ?? false)
        ? info!.tlsNote
        : fallbackTlsNote;

    return OpdsCreatedCredential(
      label: includePassword ? (_created?.device.label ?? '') : '',
      password: includePassword ? _created?.password : null,
      username: username,
      addresses: addresses,
      guides: guides,
      tlsNote: tlsNote,
    );
  }

  Future<OpdsSetupInfo?> _tryLoadInfo() async {
    try {
      return await _getInfo();
    } catch (_) {
      return null;
    }
  }
}
