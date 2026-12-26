// cspell:ignore opds OPDS
import 'package:flutter/foundation.dart';
import 'package:quark/controllers/device_app_setup_config.dart';
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/opds_setup_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/relative_time.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Coordinates one connected-apps section in Settings > Account: listing the
/// active device passwords of [config]'s scope, loading addresses and setup
/// steps, minting one-time passwords, and revoking devices. It is **Reading
/// apps & e-readers** (`books:opds`, #4921) by default, **Music player
/// apps** (`music:subsonic`, #5424) with [DeviceAppSetupConfig.musicApps], and
/// the network drive's **Device passwords** (`dav:read-write` and `dav:read`,
/// #5442) with [DeviceAppSetupConfig.networkDrive], where [access] is the
/// scope the next password gets.
///
/// Service calls arrive as injectable function parameters defaulting to
/// [OpdsSetupService], so unit tests pass fakes without a mocking library.
class OpdsSetupController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller backed by [OpdsSetupService] unless overridden.
  OpdsSetupController({
    this.config = DeviceAppSetupConfig.readingApps,
    Future<List<OpdsDevicePassword>> Function()? list,
    Future<OpdsSetupInfo> Function()? getInfo,
    Future<OpdsCreatedDevicePassword> Function({
      required String label,
      required String password,
      required String scope,
    })?
    create,
    Future<void> Function(int id) revoke = OpdsSetupService.revoke,
    String? Function()? currentUsername,
    String? Function()? fallbackBaseUrl,
  }) : _list = list ?? (() => _listScopes(config.scopes)),
       _getInfo = getInfo ?? config.getInfo,
       _create = create ?? OpdsSetupService.create,
       _access = config.scope,
       _revoke = revoke,
       _currentUsername =
           currentUsername ?? (() => AppSettings.instance.username),
       _fallbackBaseUrl = fallbackBaseUrl ?? (() => activeBaseUrl);

  /// Which kind of connected app this controller manages.
  final DeviceAppSetupConfig config;

  final Future<List<OpdsDevicePassword>> Function() _list;
  final Future<OpdsSetupInfo> Function() _getInfo;
  final Future<OpdsCreatedDevicePassword> Function({
    required String label,
    required String password,
    required String scope,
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
  String _access;

  /// The scope the next password is created with: [config]'s own, or the
  /// one of its [DeviceAppSetupConfig.accessChoices] the user picked.
  String get access => _access;

  /// Picks the scope the next password is created with. Ignores a scope
  /// that is not one of [config]'s.
  void selectAccess(String scope) {
    if (scope == _access || !config.scopes.contains(scope)) return;
    _access = scope;
    notifyListeners();
  }

  /// Active device passwords of [config]'s scope for the signed-in account.
  List<OpdsDevicePassword> get devices => _devices;

  /// Latest addresses and setup guides from [config]'s setup info endpoint.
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

  /// Loads active device passwords and setup info.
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
      _error = Errors.message(error, config.loadAction);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Clears transient dialog error and one-time created password, and puts
  /// [access] back to [config]'s default.
  void clearDialogState() {
    _dialogError = null;
    _created = null;
    _access = config.scope;
    notifyListeners();
  }

  /// Mints a new app password for [label] after confirming [password].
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
      final created = await _create(
        label: label,
        password: password,
        scope: _access,
      );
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
      _dialogError = Errors.message(error, config.createAction);
      return false;
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }

  /// Revokes the device password with [id] and reloads the list.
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
      _error = Errors.message(error, config.removeAction);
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
        accessLabel: config.accessChoices
            .where((choice) => choice.id == d.scope)
            .firstOrNull
            ?.label,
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
            url: '$trimmed${config.fallbackAddressPath}',
          ),
        );
      }
    }
    final guides = info != null && info.guides.isNotEmpty
        ? [
            for (final g in info.guides)
              OpdsGuideItem(client: g.client, steps: g.steps),
          ]
        : config.fallbackGuides;
    final username = (info?.username.isNotEmpty ?? false)
        ? info!.username
        : (_currentUsername() ?? '');
    final tlsNote = (info?.tlsNote.isNotEmpty ?? false)
        ? info!.tlsNote
        : config.fallbackTlsNote;

    return OpdsCreatedCredential(
      label: includePassword ? (_created?.device.label ?? '') : '',
      password: includePassword ? _created?.password : null,
      username: username,
      addresses: addresses,
      guides: guides,
      tlsNote: tlsNote,
    );
  }

  /// Lists the passwords of every one of [scopes], newest first. The Quark
  /// filters by one scope at a time.
  static Future<List<OpdsDevicePassword>> _listScopes(
    List<String> scopes,
  ) async {
    if (scopes.length == 1) return OpdsSetupService.list(scope: scopes.single);
    final lists = await Future.wait([
      for (final scope in scopes) OpdsSetupService.list(scope: scope),
    ]);
    return lists.expand((list) => list).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  Future<OpdsSetupInfo?> _tryLoadInfo() async {
    try {
      return await _getInfo();
    } catch (_) {
      return null;
    }
  }
}
