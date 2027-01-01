import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/account_request_history_controller.dart';
import 'package:quark/controllers/activity_controller.dart';
import 'package:quark/controllers/groups_controller.dart';
import 'package:quark/controllers/invitations_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/controllers/users_controller.dart';
import 'package:quark/models/user_invitation.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/users/activity_section.dart';
import 'package:quark/widgets/users/recent_decisions/recent_decisions_list.dart';
import 'package:quark/widgets/users/show_household_sheet_dialog.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings' People section (#4152), which was the Users page (#1662).
///
/// One list, in four sections: **Requests**,
/// the account requests waiting for approval and whether the Quark takes
/// requests at all; **People**, every account on the Quark with what an
/// admin can do to each, the Quark's default apps (#5132) and adding one;
/// **Groups** (#1910), creating,
/// renaming and deleting one and who is in each; **Recent decisions**,
/// the requests admins recently approved or denied (#2730); and **Activity
/// log**, what was done to every account and by whom (#5448).
///
/// The router only opens it for an admin, and the Quark refuses its requests
/// from anyone else.
class PeopleTab extends StatefulWidget {
  /// Creates the tab.
  const PeopleTab({this.onRefreshingChanged, super.key});

  /// Called with whether a refresh is in flight whenever that changes, so
  /// the page's app bar can show it.
  final ValueChanged<bool>? onRefreshingChanged;

  @override
  State<PeopleTab> createState() => _PeopleTabState();
}

class _PeopleTabState extends State<PeopleTab>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final _controller = UsersController(
    selfUsername: AppSettings.instance.username,
  );
  final _invitations = InvitationsController();
  final _groups = GroupsController();
  final _history = AccountRequestHistoryController();
  final _activity = ActivityController.household(
    onSeen: NotificationsController.instance.load,
  );
  final _peopleSectionKey = GlobalKey();
  late final Listenable _controllers = Listenable.merge([
    _controller,
    _invitations,
    _groups,
    _history,
    AppSettings.instance.apps,
  ]);
  StreamSubscription<FileEvent>? _eventSub;

  @override
  void didChangeRefreshing() => widget.onRefreshingChanged?.call(isRefreshing);

  @override
  void initState() {
    super.initState();
    EventsService.instance.start();
    // Another admin's change to an account, a group or its members, or a new
    // request, from any client, shows up here without a reload.
    _eventSub = EventsService.instance.events.listen((event) {
      if (event.kind == 'account_changed' || event.kind == 'access_changed') {
        manualRefresh();
      }
    });
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _controller.dispose();
    _invitations.dispose();
    _groups.dispose();
    _history.dispose();
    _activity.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() async {
    await Future.wait([
      _controller.load(),
      _invitations.load(),
      _groups.load(),
      _history.load(),
      _activity.load(),
    ]);
  }

  /// Waits for [action] and says why it failed, if it did. [failure] is the
  /// action phrase for [Errors.message]. Given [success], it also says what
  /// worked, for an action whose row leaves the screen (#2482).
  Future<void> _report(
    Future<Object?> action,
    String failure, {
    String? success,
  }) async {
    final error = await action;
    final message = error == null ? success : Errors.message(error, failure);
    if (message == null || !mounted) return;
    showMessage(context, message);
  }

  /// Goes to the direct message with [username] in chat (#2423).
  Future<void> _message(String username) async {
    try {
      final channelId = await _controller.message(username);
      if (mounted) context.go(AppRoutes.chatChannel('$channelId'));
    } catch (error) {
      if (mounted) {
        showMessage(context, Errors.message(error, 'message $username'));
      }
    }
  }

  /// Waits for an approve or deny and, when it worked, reloads the decisions
  /// it just added to. Returns what [decision] did, for [_report].
  Future<Object?> _decide(Future<Object?> decision) async {
    final error = await decision;
    if (error == null) unawaited(_history.load());
    return error;
  }

  /// The apps this Quark can grant; an older one knows fewer (#5325).
  Set<GrantableApp> get _availableApps =>
      GrantableApp.fromIds(AppSettings.instance.grantableApps);

  /// Shows [AccountAppsDialog] and submits through [onConfirm]. Keeps the
  /// dialog open on failure with `Errors.message`, returning whether it saved.
  Future<bool> _openAppsDialog({
    required String title,
    required String submitLabel,
    required Set<GrantableApp> initialApps,
    GrantableApp? initialLandingApp,
    bool showLandingApp = true,
    String keyPrefix = 'account_apps',
    required String failureAction,
    required Future<Object?> Function(AccountAppsSelection selection) onConfirm,
  }) async {
    final submitting = ValueNotifier<bool>(false);
    final errorText = ValueNotifier<String?>(null);
    var disposed = false;
    var saved = false;
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => ListenableBuilder(
          listenable: Listenable.merge([submitting, errorText]),
          builder: (dialogContext, _) => AccountAppsDialog(
            title: title,
            submitLabel: submitLabel,
            initialApps: initialApps,
            availableApps: _availableApps,
            initialLandingApp: initialLandingApp,
            showLandingApp: showLandingApp,
            keyPrefix: keyPrefix,
            isSubmitting: submitting.value,
            error: errorText.value,
            onCancel: () => Navigator.of(dialogContext).pop(),
            onSubmit: (selection) async {
              if (submitting.value) return;
              submitting.value = true;
              errorText.value = null;
              final error = await onConfirm(selection);
              if (disposed || !dialogContext.mounted) return;
              submitting.value = false;
              if (error == null) {
                saved = true;
                Navigator.of(dialogContext).pop();
              } else {
                errorText.value = Errors.message(error, failureAction);
              }
            },
          ),
        ),
      );
    } finally {
      disposed = true;
      submitting.dispose();
      errorText.dispose();
    }
    return saved;
  }

  Future<void> _approveRequest(String username) async {
    final approved = await _openAppsDialog(
      title: 'Approve $username',
      submitLabel: 'Approve',
      initialApps: _controller.defaultApps ?? _availableApps,
      failureAction: "approve $username's request",
      onConfirm: (selection) => _decide(
        _controller.approve(
          username,
          apps: selection.apps,
          landingApp: selection.landingApp,
        ),
      ),
    );
    if (approved && mounted) {
      showMessage(context, 'Approved $username. They can sign in now.');
    }
  }

  Future<void> _openEditAppsDialog(String username) async {
    final initialApps = _controller.appsFor(username);
    if (initialApps == null) return;
    await _openAppsDialog(
      title: 'Apps for $username',
      submitLabel: 'Save',
      initialApps: initialApps,
      initialLandingApp: _controller.landingAppFor(username),
      failureAction: 'update apps for $username',
      onConfirm: (selection) => _controller.setApps(
        username,
        selection.apps,
        updateLandingApp: selection.landingAppChanged,
        landingApp: selection.landingApp,
      ),
    );
  }

  /// Opens the dialog that changes the Quark's default apps (#5132), the same
  /// picker an account's apps use, without an opening app.
  Future<void> _openDefaultAppsDialog(Set<GrantableApp> current) async {
    await _openAppsDialog(
      title: 'Default apps',
      submitLabel: 'Save',
      initialApps: current,
      showLandingApp: false,
      keyPrefix: 'default_apps',
      failureAction: 'save the default apps',
      onConfirm: (selection) => _controller.setDefaultApps(selection.apps),
    );
  }

  /// Opens the dialog that prepares and prints a one-page household sheet
  /// on the device (#5224).
  Future<void> _openHouseholdSheetDialog() async {
    final admins = _controller.hasLoaded
        ? [
            for (final user in _controller.accounts)
              if (user.isAdmin && user.status == UserAccountStatus.active)
                user.username,
          ]
        : [
            if (_controller.selfUsername case final self? when self.isNotEmpty)
              self,
          ];
    await showHouseholdSheetDialog(
      context,
      adminUsernames: admins,
      onNameSecondAdult: _focusPeopleSection,
    );
  }

  void _focusPeopleSection() {
    final sectionContext = _peopleSectionKey.currentContext;
    if (sectionContext != null) {
      unawaited(Scrollable.ensureVisible(sectionContext));
    }
  }

  /// Opens the invite-person dialog (#4450), then shows the one-time QR code
  /// and link dialog once the invitation is created.
  Future<void> _openInviteDialog() async {
    _invitations.clearCreateError();
    CreatedInvitation? created;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _invitations,
        builder: (dialogContext, _) {
          final error = _invitations.createError;
          return InviteUserDialog(
            initialApps: _controller.defaultApps ?? _availableApps,
            availableApps: _availableApps,
            isSubmitting: _invitations.isCreating,
            error: error == null
                ? null
                : Errors.message(error, 'create the invitation'),
            onCancel: () => Navigator.of(dialogContext).pop(),
            onSubmit: (input) async {
              final result = await _invitations.create(
                input,
                defaultApps: _controller.defaultApps,
              );
              if (result != null && dialogContext.mounted) {
                created = result;
                Navigator.of(dialogContext).pop();
              }
            },
          );
        },
      ),
    );
    final invitation = created;
    if (invitation == null || !mounted) return;
    final qrLink = _invitations.qrLinkFor(invitation);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ShareInvitationDialog(
        username: invitation.username,
        qrLink: qrLink,
        expiresLabel: 'Works once, for 7 days.',
        onCopyLink: () => copyToClipboard(
          dialogContext,
          qrLink,
          message: 'Invitation link copied',
        ),
        onCopyCode: () => copyToClipboard(
          dialogContext,
          invitation.code,
          message: 'Invitation code copied',
        ),
        onDone: () => Navigator.of(dialogContext).pop(),
      ),
    );
  }

  /// Opens the add-account dialog. It rebuilds with the controller, so a
  /// refusal such as a taken name shows in the open dialog, and it closes
  /// once the account exists.
  Future<void> _openCreateDialog() async {
    _controller.clearCreateError();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _controller,
        builder: (dialogContext, _) {
          final error = _controller.createError;
          return CreateUserDialog(
            initialApps: _controller.defaultApps ?? _availableApps,
            availableApps: _availableApps,
            isSubmitting: _controller.isCreating,
            error: error == null ? null : Errors.message(error, 'add the user'),
            onCancel: () => Navigator.of(dialogContext).pop(),
            onSubmit: (input) async {
              final created = await _controller.create(input);
              if (created && dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            },
          );
        },
      ),
    );
  }

  /// Asks before deleting [username], then deletes (#1909).
  Future<void> _confirmDelete(String username) async {
    final confirmed = await confirmDestructive(
      context,
      title: 'Delete $username?',
      body: "$username can't sign in again. Their files become yours.",
      keyPrefix: 'delete_user',
    );
    if (!confirmed || !mounted) return;
    await _report(_controller.delete(username), 'delete $username');
  }

  /// Asks before making [username] an admin, naming what it gives them,
  /// then promotes (#5223). Canceling changes nothing.
  Future<void> _confirmPromote(String username) async {
    final confirmed = await confirmDestructive(
      context,
      title: 'Make $username an admin?',
      body:
          "They can open everyone's files and photos, including photos marked "
          'private, remove accounts, including yours, and reset this Quark. '
          "They can't open your vault or your private chats.",
      keyPrefix: 'promote_user',
      confirmLabel: 'Make admin',
      destructive: false,
    );
    if (!confirmed || !mounted) return;
    await _report(_controller.promote(username), 'make $username an admin');
  }

  /// Opens the dialog naming a new group, or renaming [group]. It rebuilds
  /// with the controller, so a refusal such as a taken name shows in the open
  /// dialog, and it closes once the name is saved.
  Future<void> _openGroupNameDialog([GroupItem? group]) async {
    _groups.clearSaveError();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _groups,
        builder: (dialogContext, _) {
          final error = _groups.saveError;
          return QuarkNameDialog(
            title: group == null ? 'New group' : 'Rename ${group.name}',
            label: 'Group name',
            submitLabel: group == null ? 'Create' : 'Rename',
            initialName: group?.name ?? '',
            maxLength: 64,
            isSubmitting: _groups.isSaving,
            error: error == null
                ? null
                : Errors.message(
                    error,
                    group == null ? 'create the group' : 'rename the group',
                  ),
            onCancel: () => Navigator.of(dialogContext).pop(),
            onSubmit: (name) async {
              final saved = group == null
                  ? await _groups.create(name)
                  : await _groups.rename(group.id, name);
              if (saved && dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            },
          );
        },
      ),
    );
  }

  /// Opens the rename dialog for the group with [id].
  void _renameGroup(int id) {
    final group = _groups.group(id);
    if (group != null) _openGroupNameDialog(group);
  }

  /// Asks before deleting the group with [id], then deletes it.
  Future<void> _confirmDeleteGroup(int id) async {
    final group = _groups.group(id);
    if (group == null) return;
    final confirmed = await confirmDestructive(
      context,
      title: 'Delete ${group.name}?',
      body:
          'Stops sharing items with ${group.name}. Member accounts and files '
          'stay.',
      keyPrefix: 'delete_group',
    );
    if (!confirmed || !mounted) return;
    await _report(_groups.delete(id), 'delete the group');
  }

  /// Opens the members of the group with [id] in a sheet that rebuilds with
  /// both controllers, so a member added or removed shows once the groups
  /// reload. A refusal shows in the sheet, where a snack bar would be hidden
  /// under it.
  Future<void> _openMembers(int id) async {
    final name = _groups.group(id)?.name;
    if (name == null) return;
    final message = ValueNotifier<String?>(null);
    await showQuarkSheet<void>(
      context,
      title: 'Members of $name',
      builder: (sheetContext) => ListenableBuilder(
        listenable: Listenable.merge([_controllers, message]),
        builder: (sheetContext, _) {
          final group = _groups.group(id);
          // Deleted while the sheet was open, here or on another client.
          if (group == null) return const SizedBox.shrink();

          Future<void> change(Future<Object?> request, String action) async {
            final error = await request;
            if (!sheetContext.mounted) return;
            message.value = error == null
                ? null
                : Errors.message(error, action);
          }

          return GroupMembersSheet(
            group: group,
            candidates: _controller.activeAccounts,
            busyIds: _groups.busyMemberIds,
            error: message.value,
            onAdd: (userId) =>
                change(_groups.addMember(id, userId), 'add the member'),
            onRemove: (userId) =>
                change(_groups.removeMember(id, userId), 'remove the member'),
          );
        },
      ),
    );
    message.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controllers,
      builder: (context, _) {
        final c = _controller;
        final loadError = c.error;
        final isLoading = !c.hasLoaded && loadError == null;
        // A failed refresh keeps the last good rows on screen.
        final shownError = c.hasLoaded || loadError == null
            ? null
            : Errors.message(loadError, 'load the accounts');
        final accessRequestsEnabled = c.accessRequestsEnabled;
        final inv = _invitations;
        final invLoadError = inv.error;
        final invShownError = inv.hasLoaded || invLoadError == null
            ? null
            : Errors.message(invLoadError, 'load pending invitations');
        final g = _groups;
        final groupsLoadError = g.error;
        final groupsShownError = g.hasLoaded || groupsLoadError == null
            ? null
            : Errors.message(groupsLoadError, 'load groups');
        final h = _history;
        final historyLoadError = h.error;
        final historyShownError = h.hasLoaded || historyLoadError == null
            ? null
            : Errors.message(historyLoadError, 'load recent decisions');
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            QuarkSection(
              title: 'Requests',
              child: PendingRequestList(
                requests: c.pending,
                isLoading: isLoading,
                error: shownError,
                busyUsernames: c.busyUsernames,
                onApprove: _approveRequest,
                onDeny: (username) => _report(
                  _decide(c.deny(username)),
                  "deny $username's request",
                  success: "Denied $username's request.",
                ),
              ),
            ),
            if (accessRequestsEnabled != null)
              AccessRequestsTile(
                enabled: accessRequestsEnabled,
                isBusy: c.isSavingAccessRequests,
                onChanged: (enabled) => _report(
                  c.setAccessRequestsEnabled(enabled),
                  enabled
                      ? 'turn account requests on'
                      : 'turn account requests off',
                ),
              ),
            if (accessRequestsEnabled != null && c.sharedScreensEnabled != null)
              const Divider(height: 1),
            if (c.sharedScreensEnabled case final shared?)
              SharedScreensTile(
                enabled: shared,
                isBusy: c.isSavingSharedScreens,
                onChanged: (enabled) => _report(
                  c.setSharedScreensEnabled(enabled),
                  enabled
                      ? 'let several people use one photo frame'
                      : 'keep each photo frame to one person',
                ),
              ),
            const SizedBox(height: 24),
            QuarkSection(
              key: _peopleSectionKey,
              title: 'People',
              actions: [
                FilledButton.icon(
                  key: const ValueKey('users_invite'),
                  onPressed: _openInviteDialog,
                  icon: const Icon(QuarkIcons.person_add_outlined),
                  label: const Text('Invite'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('users_add'),
                  onPressed: _openCreateDialog,
                  icon: const Icon(QuarkIcons.add),
                  label: const Text('Add user'),
                ),
              ],
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (inv.items.isNotEmpty || invShownError != null) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        'Pending invitations',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    PendingInvitationList(
                      invitations: inv.items,
                      error: invShownError,
                      busyIds: inv.busyIds,
                      onCancel: (id) => _report(
                        inv.cancel(id),
                        'cancel the invitation',
                        success: 'Invitation canceled.',
                      ),
                    ),
                    const Divider(height: 1),
                  ],
                  if (c.defaultApps case final defaults?)
                    DefaultAppsTile(
                      apps: defaults,
                      onEdit: () => _openDefaultAppsDialog(defaults),
                    ),
                  UserList(
                    users: c.accounts,
                    selfUsername: c.selfUsername,
                    isLoading: isLoading,
                    error: shownError,
                    busyUsernames: c.busyUsernames,
                    onMessage: AppSettings.instance.hasApp(AppId.chat)
                        ? _message
                        : null,
                    onEditApps: _openEditAppsDialog,
                    onResetApps: (username) => _report(
                      c.resetApps(username),
                      'reset the apps for $username',
                      success: '$username uses the default apps now.',
                    ),
                    onPromote: _confirmPromote,
                    onDemote: (username) => _report(
                      c.demote(username),
                      'remove $username as an admin',
                    ),
                    onDisable: (username) =>
                        _report(c.disable(username), 'disable $username'),
                    onEnable: (username) =>
                        _report(c.enable(username), 'enable $username'),
                    onDelete: _confirmDelete,
                  ),
                  const Divider(height: 1),
                  HouseholdSheetTile(onPrint: _openHouseholdSheetDialog),
                ],
              ),
            ),
            const SizedBox(height: 24),
            QuarkSection(
              title: 'Groups',
              child: GroupList(
                groups: g.groups,
                isLoading: !g.hasLoaded && groupsLoadError == null,
                error: groupsShownError,
                busyIds: g.busyGroupIds,
                onCreate: () => _openGroupNameDialog(),
                onMembers: _openMembers,
                onRename: _renameGroup,
                onDelete: _confirmDeleteGroup,
              ),
            ),
            const SizedBox(height: 24),
            QuarkSection(
              title: 'Recent decisions',
              child: RecentDecisionsList(
                decisions: h.decisions,
                isLoading: !h.hasLoaded && historyLoadError == null,
                error: historyShownError,
              ),
            ),
            const SizedBox(height: 24),
            QuarkSection(
              title: 'Activity log',
              child: ActivitySection(household: true, controller: _activity),
            ),
          ],
        );
      },
    );
  }
}
