import 'package:flutter/foundation.dart';
import 'package:quark/models/invite_link.dart';
import 'package:quark/models/user_invitation.dart';
import 'package:quark/services/invitations_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ListInvitationsFn = Future<List<UserInvitation>> Function();
typedef CreateInvitationFn =
    Future<CreatedInvitation> Function({
      required String username,
      List<String>? apps,
      String? landingApp,
    });
typedef CancelInvitationFn = Future<void> Function(int id);

/// State behind Settings > People's family-member invitations (#4450):
/// loading pending invitations, creating a new invitation, formatting its
/// shareable QR/app link, and canceling pending invitations.
///
/// Service calls arrive as injectable function parameters defaulting to
/// [InvitationsService], so tests pass fakes without a mocking library.
class InvitationsController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller.
  InvitationsController({
    ListInvitationsFn listInvitations = InvitationsService.list,
    CreateInvitationFn createInvitation = InvitationsService.create,
    CancelInvitationFn cancelInvitation = InvitationsService.cancel,
    Uri? origin,
    DateTime Function() now = DateTime.now,
  }) : _listInvitations = listInvitations,
       _createInvitation = createInvitation,
       _cancelInvitation = cancelInvitation,
       _origin = origin ?? (kIsWeb ? Uri.base : null),
       _now = now;

  final ListInvitationsFn _listInvitations;
  final CreateInvitationFn _createInvitation;
  final CancelInvitationFn _cancelInvitation;
  final Uri? _origin;
  final DateTime Function() _now;

  List<UserInvitation> _invitations = const [];
  bool _hasLoaded = false;
  Object? _error;
  bool _isCreating = false;
  Object? _createError;
  final Set<int> _busyIds = {};
  int _generation = 0;

  /// Pending invitations mapped for `PendingInvitationList`.
  List<PendingInvitationItem> get items => [
    for (final inv in _invitations)
      PendingInvitationItem(
        id: inv.id,
        username: inv.username,
        expiresLabel: formatExpiresIn(inv.expiresAt, now: _now()),
      ),
  ];

  /// Whether at least one load succeeded.
  bool get hasLoaded => _hasLoaded;

  /// Why the last load failed, or null.
  Object? get error => _error;

  /// Whether an invitation is currently being created.
  bool get isCreating => _isCreating;

  /// Why the last create call failed, or null.
  Object? get createError => _createError;

  /// Invitation ids with a cancel call currently in flight.
  Set<int> get busyIds => Set.unmodifiable(_busyIds);

  /// Loads every active pending invitation.
  Future<void> load() async {
    final generation = ++_generation;
    notifyListeners();
    try {
      final list = await _listInvitations();
      if (isDisposed || generation != _generation) return;
      _invitations = list;
      _error = null;
      _hasLoaded = true;
    } catch (error) {
      if (isDisposed || generation != _generation) return;
      _error = error;
    } finally {
      if (!isDisposed && generation == _generation) {
        notifyListeners();
      }
    }
  }

  /// Creates an invitation for [input], omitting apps when they match
  /// [defaultApps] so the new account follows the Quark's defaults (#5132).
  ///
  /// Returns the created invitation (including its one-time code) on success,
  /// or null when [createError] now holds the failure.
  Future<CreatedInvitation?> create(
    InviteUserInput input, {
    Set<GrantableApp>? defaultApps,
  }) async {
    if (_isCreating) return null;
    _isCreating = true;
    _createError = null;
    notifyListeners();
    try {
      final apps = defaultApps != null && setEquals(input.apps, defaultApps)
          ? null
          : GrantableApp.toIds(input.apps);
      final created = await _createInvitation(
        username: input.username,
        apps: apps,
        landingApp: input.landingApp?.id,
      );
      await load();
      return created;
    } catch (error) {
      if (!isDisposed) _createError = error;
      return null;
    } finally {
      _isCreating = false;
      notifyListeners();
    }
  }

  /// Clears the previous create failure before opening the dialog fresh.
  void clearCreateError() {
    if (_createError == null) return;
    _createError = null;
    notifyListeners();
  }

  /// Cancels the pending invitation with [id]. Returns null on success, or the
  /// raw failure for the page to turn into copy with `Errors`.
  Future<Object?> cancel(int id) async {
    if (_busyIds.contains(id)) return null;
    _busyIds.add(id);
    notifyListeners();
    try {
      await _cancelInvitation(id);
      await load();
      return null;
    } catch (error) {
      return error;
    } finally {
      _busyIds.remove(id);
      notifyListeners();
    }
  }

  /// Builds the `quark://app/invite?...` link for [created] that fits in a QR
  /// code and opens the Quark app pointed at this Quark.
  String qrLinkFor(CreatedInvitation created) => InviteLink.forCreated(
    code: created.code,
    hosts: created.hosts,
    quarkName: created.quarkName,
    certificateSha256: created.certificateSha256,
    origin: _origin,
  ).toAppUri().toString();

  /// Plain-language expiry sentence for [expiresAt], such as
  /// `"Expires in 6 days"` or `"Expires in 4 hours"`.
  static String formatExpiresIn(DateTime expiresAt, {DateTime? now}) {
    final remaining = expiresAt.toUtc().difference(
      (now ?? DateTime.now()).toUtc(),
    );
    if (remaining <= Duration.zero) return 'Expired';
    if (remaining.inDays >= 1) {
      final days = remaining.inDays;
      return days == 1 ? 'Expires in 1 day' : 'Expires in $days days';
    }
    if (remaining.inHours >= 1) {
      final hours = remaining.inHours;
      return hours == 1 ? 'Expires in 1 hour' : 'Expires in $hours hours';
    }
    final minutes = remaining.inMinutes.clamp(1, 59);
    return minutes == 1 ? 'Expires in 1 minute' : 'Expires in $minutes minutes';
  }
}
