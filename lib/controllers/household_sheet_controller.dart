import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:quark/models/hostname_status.dart';
import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/hostname_service.dart';
import 'package:quark/services/identity_service.dart';
import 'package:quark/utils/household_sheet_document.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/widgets/calendar/calendar_print_dialog_host.dart'
    show LoadPrintThemeFn, PrintPdfFn, loadCalendarPrintTheme, printCalendarPdf;
import 'package:quark_widgets/quark_widgets.dart';

/// Coordinates loading Quark details and building the one-page printable
/// household sheet on the device (#5224).
///
/// Nothing is saved to the Quark or to local storage, and no new backend
/// endpoint is used: the Quark's home address, ID, and `/connect?id=` link
/// come from `GET /api/v1/identity/connect`, and its name comes from
/// `GET /api/v1/hostname` with a fallback to the active saved host name or
/// home address.
///
/// Service and print calls arrive as injectable function parameters so tests
/// pass fakes without a mocking library.
class HouseholdSheetController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for a dialog showing [adminUsernames].
  HouseholdSheetController({
    required List<String> adminUsernames,
    Future<QuarkConnectInfo> Function() getConnectInfo =
        IdentityService.getConnectInfo,
    Future<HostnameStatus> Function() getHostname = HostnameService.getStatus,
    String? Function() activeHostName = _defaultActiveHostName,
    PrintPdfFn printPdf = printCalendarPdf,
    LoadPrintThemeFn loadTheme = loadCalendarPrintTheme,
    DateTime Function() clock = DateTime.now,
  }) : adminUsernames = List.unmodifiable(adminUsernames),
       _getConnectInfo = getConnectInfo,
       _getHostname = getHostname,
       _activeHostName = activeHostName,
       _printPdf = printPdf,
       _loadTheme = loadTheme,
       _clock = clock;

  /// Active admin usernames printed on the sheet.
  final List<String> adminUsernames;

  final Future<QuarkConnectInfo> Function() _getConnectInfo;
  final Future<HostnameStatus> Function() _getHostname;
  final String? Function() _activeHostName;
  final PrintPdfFn _printPdf;
  final LoadPrintThemeFn _loadTheme;
  final DateTime Function() _clock;

  static String? _defaultActiveHostName() =>
      AppSettings.instance.activeHostEntry?.name;

  QuarkConnectInfo? _connectInfo;
  HostnameStatus? _hostname;
  bool _isLoading = false;
  Object? _loadError;
  bool _isPrinting = false;
  Object? _printError;
  int _generation = 0;

  /// Whether there is currently at most one active admin on this Quark.
  bool get hasOnlyOneAdmin => adminUsernames.length <= 1;

  /// Whether connection details are currently being fetched.
  bool get isLoading => _isLoading;

  /// Raw failure from the last [load] attempt, or null. The UI formats it
  /// with `Errors.message`.
  Object? get loadError => _loadError;

  /// Whether a PDF build / print dialog hand-off is in flight.
  bool get isPrinting => _isPrinting;

  /// Raw failure from the last [printSheet] attempt, or null. The UI formats
  /// it with `Errors.message`.
  Object? get printError => _printError;

  /// The Quark's name: advertised/system hostname when available, else the
  /// saved host label (ignoring the generic `'Default'`), else the `.local`
  /// host name, else `'Quark'`.
  String get quarkName {
    final networkName = _hostname?.networkName.trim() ?? '';
    if (networkName.isNotEmpty) return networkName;
    final saved = _activeHostName()?.trim() ?? '';
    if (saved.isNotEmpty && saved != 'Default') return saved;
    final host = Uri.tryParse(homeAddress)?.host ?? '';
    if (host.isNotEmpty) {
      return host.endsWith('.local')
          ? host.substring(0, host.length - '.local'.length)
          : host;
    }
    return 'Quark';
  }

  /// The Quark's home network address (never its remote access address).
  String get homeAddress => _connectInfo?.homeAddress.trim() ?? '';

  /// The Quark's short ID fingerprint.
  String get quarkId => _connectInfo?.fingerprint.trim() ?? '';

  /// The validated `/connect?id=` pairing link for the QR code.
  String get pairingLink => householdSheetQrLink(
    homeAddress: homeAddress,
    quarkId: quarkId,
    pairingLink: _connectInfo?.pairingLink ?? '',
  );

  /// Loads the Quark's connect info and (best-effort) hostname.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    _loadError = null;
    notifyListeners();
    try {
      final connectFuture = _getConnectInfo();
      final hostnameFuture = _getHostname().then<HostnameStatus?>(
        (status) => status,
        onError: (_) => null,
      );
      final connect = await connectFuture;
      final hostname = await hostnameFuture;
      if (isDisposed || generation != _generation) return;
      _connectInfo = connect;
      _hostname = hostname;
      _loadError = null;
    } catch (error) {
      if (isDisposed || generation != _generation) return;
      _loadError = error;
    } finally {
      if (!isDisposed && generation == _generation) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Builds the one-page household sheet with [fields] and opens the
  /// platform's print dialog. Returns true on success; on failure keeps
  /// [printError] set and returns false.
  Future<bool> printSheet(HouseholdSheetFields fields) async {
    if (_isPrinting || _isLoading || _loadError != null) return false;
    _isPrinting = true;
    _printError = null;
    notifyListeners();
    try {
      final content = buildHouseholdSheetContent(
        HouseholdSheetInput(
          quarkName: quarkName,
          homeAddress: homeAddress,
          quarkId: quarkId,
          pairingLink: pairingLink,
          adminUsernames: adminUsernames,
          printedOn: _clock(),
          fields: fields,
        ),
      );
      final pw.ThemeData theme = await _loadTheme();
      final name = quarkName.isEmpty
          ? 'Household sheet'
          : 'Household sheet - $quarkName';
      await _printPdf(
        (PdfPageFormat format) => buildHouseholdSheetDocument(
          content,
          format: format,
          theme: theme,
        ).save(),
        name,
      );
      return true;
    } catch (error) {
      if (!isDisposed) _printError = error;
      return false;
    } finally {
      if (!isDisposed) {
        _isPrinting = false;
        notifyListeners();
      }
    }
  }
}
