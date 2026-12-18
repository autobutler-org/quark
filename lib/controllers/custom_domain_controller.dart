import 'package:flutter/foundation.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Custom domain state on Quark admin › Network (#1558): loads the configured
/// subdomain and expected MagicDNS CNAME target, saves or clears it, and runs
/// live on-demand DNS CNAME verification.
///
/// If the Quark answers 404 (an older server without `/settings/custom-domain`),
/// [isSupported] becomes false so the card hides cleanly.
///
/// Service calls arrive as injectable function parameters defaulting to
/// [RemoteAccessService], so unit tests pass fakes without a mocking library.
class CustomDomainController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller backed by [RemoteAccessService] unless overridden.
  CustomDomainController({
    Future<CustomDomainStatus> Function() getCustomDomain =
        RemoteAccessService.getCustomDomain,
    Future<CustomDomainStatus> Function(String domain) setCustomDomain =
        RemoteAccessService.setCustomDomain,
    Future<CustomDomainStatus> Function() clearCustomDomain =
        RemoteAccessService.clearCustomDomain,
  }) : _getCustomDomain = getCustomDomain,
       _setCustomDomain = setCustomDomain,
       _clearCustomDomain = clearCustomDomain;

  final Future<CustomDomainStatus> Function() _getCustomDomain;
  final Future<CustomDomainStatus> Function(String domain) _setCustomDomain;
  final Future<CustomDomainStatus> Function() _clearCustomDomain;

  CustomDomainStatus? _status;
  bool _supported = true;
  bool _isLoading = false;
  bool _isSaving = false;
  bool _isChecking = false;
  String? _error;

  /// The last status snapshot from the Quark, or null before the first load.
  CustomDomainStatus? get status => _status;

  /// Whether the Quark supports the custom-domain endpoints. False on 404.
  bool get isSupported => _supported;

  /// Whether initial status is loading.
  bool get isLoading => _isLoading;

  /// Whether saving or clearing the custom domain is in flight.
  bool get isSaving => _isSaving;

  /// Whether a live DNS verification check is in flight.
  bool get isChecking => _isChecking;

  /// Why the last request failed, formatted through [Errors], or null.
  String? get error => _error;

  /// Current verification status, defaulting to [CustomDomainVerificationStatus.unconfigured].
  CustomDomainVerificationStatus get verificationStatus =>
      _status?.status ?? CustomDomainVerificationStatus.unconfigured;

  /// Reads the current custom domain configuration and checks live DNS.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _status = await _getCustomDomain();
      _supported = true;
    } on ApiException catch (error) {
      if (error.statusCode == 404) {
        _supported = false;
        _status = null;
        _error = null;
      } else {
        debugPrint('[custom_domain_controller.dart] Load failed: $error');
        _error = Errors.message(error, 'load custom domain settings');
      }
    } catch (error) {
      debugPrint('[custom_domain_controller.dart] Load failed: $error');
      _error = Errors.message(error, 'load custom domain settings');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Re-checks live DNS CNAME propagation on demand.
  Future<void> checkDns() async {
    _isChecking = true;
    _error = null;
    notifyListeners();
    try {
      _status = await _getCustomDomain();
      _supported = true;
    } catch (error) {
      debugPrint('[custom_domain_controller.dart] Check DNS failed: $error');
      _error = Errors.message(error, 'check DNS records');
    } finally {
      _isChecking = false;
      notifyListeners();
    }
  }

  /// Saves [domain] and checks live DNS propagation. Returns null on success,
  /// or user-facing error copy from [Errors].
  Future<String?> save(String domain) async {
    _isSaving = true;
    _error = null;
    notifyListeners();
    try {
      _status = await _setCustomDomain(domain);
      _supported = true;
      return null;
    } catch (error) {
      debugPrint('[custom_domain_controller.dart] Save failed: $error');
      final message = Errors.customDomain(error, 'save the custom domain');
      _error = message;
      return message;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Clears any saved custom domain. Returns null on success, or user-facing
  /// error copy from [Errors].
  Future<String?> clearDomain() async {
    _isSaving = true;
    _error = null;
    notifyListeners();
    try {
      _status = await _clearCustomDomain();
      _supported = true;
      return null;
    } catch (error) {
      debugPrint('[custom_domain_controller.dart] Clear failed: $error');
      final message = Errors.message(error, 'clear the custom domain');
      _error = message;
      return message;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Resets local state when no Quark host is active.
  void reset() {
    _status = null;
    _supported = true;
    _isLoading = false;
    _isSaving = false;
    _isChecking = false;
    _error = null;
    notifyListeners();
  }
}
