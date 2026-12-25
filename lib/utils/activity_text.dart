import 'package:flutter/widgets.dart' show IconData;
import 'package:quark_icons/quark_icons.dart';

/// The words for the audit log (#5448): one plain sentence per event, the
/// same in Account activity, the admin Activity log and the bell. The Quark
/// sends an action name and usernames and no text, so the copy is the app's.
abstract final class ActivityText {
  /// What happened, as one sentence, for the account named [self] reading it:
  /// "Alex made you an admin." when [target] is [self], and "Alex made Sam an
  /// admin." when it is not. An empty [actor] is the Quark itself. An action
  /// this app does not know, such as one a newer Quark added, gets a
  /// sentence that is still true.
  ///
  /// [own] says the event was done to the reader whatever [target] holds,
  /// for a caller that knows so without a username to compare.
  static String sentence({
    required String action,
    required String actor,
    required String target,
    required String? self,
    String scope = '',
    bool own = false,
  }) {
    own = own || (target.isNotEmpty && target == self);
    final who = actor.isEmpty
        ? 'This Quark'
        : actor == self
        ? 'You'
        : actor;
    final whom = own ? 'you' : _orSomeone(target);
    final whose = own ? 'your' : "${_orSomeone(target)}'s";
    final capitalWhose = own ? 'Your' : whose;
    return switch (action) {
      'account.created' => '$who created $whose account.',
      'account.approved' => '$who approved $whose account request.',
      'account.denied' => '$who denied $whose account request.',
      'account.promoted_admin' => '$who made $whom an admin.',
      'account.demoted_admin' => '$who removed $whom as an admin.',
      'account.disabled' => '$who turned off $whose account.',
      'account.enabled' => '$who turned $whose account back on.',
      'account.deleted' => '$who deleted $whose account.',
      'account.apps_changed' =>
        own
            ? '$who changed which apps you can use.'
            : '$who changed which apps $whom can use.',
      'group.member_added' => '$who added $whom to ${_group(scope)}.',
      'group.member_removed' => '$who removed $whom from ${_group(scope)}.',
      'auth.password_changed' => '$capitalWhose password was changed.',
      'auth.recovery_completed' =>
        '$capitalWhose password was reset with the recovery phrase.',
      'auth.recovery_key_rotated' =>
        '$capitalWhose recovery phrase was replaced.',
      'path_access.admin_changed' =>
        '$who changed who can open ${_folder(scope, whose)}.',
      'share_link.admin_revoked' =>
        '$who removed $whose public link${_link(scope)}.',
      _ =>
        own
            ? 'Something changed on your account.'
            : "Something changed on $whose account.",
    };
  }

  /// The glyph for an [action], by what kind of thing it touched.
  static IconData icon(String action) => switch (action.split('.').first) {
    'account' => QuarkIcons.person_outline,
    'group' => QuarkIcons.group_outlined,
    'auth' => QuarkIcons.lock_outline,
    'path_access' => QuarkIcons.share_outlined,
    'share_link' => QuarkIcons.link_off,
    _ => QuarkIcons.access_time_outlined,
  };

  static String _orSomeone(String name) => name.isEmpty ? 'someone' : name;

  /// "the group Parents" from a `group:Parents` scope.
  static String _group(String scope) {
    final name = scope.startsWith('group:') ? scope.substring(6) : '';
    return name.isEmpty ? 'a group' : 'the group $name';
  }

  /// " for Vacation 2026" from a `share_link:Vacation 2026` scope.
  static String _link(String scope) {
    final name = scope.startsWith('share_link:') ? scope.substring(11) : '';
    return name.isEmpty ? '' : ' for $name';
  }

  /// "your folder Home › Taxes" from the path `users/mom/Taxes`: a home
  /// folder reads as Home, since that is what Files calls it.
  static String _folder(String scope, String whose) {
    final parts = scope.split('/').where((part) => part.isNotEmpty).toList();
    if (parts.isEmpty) return '$whose files';
    if (parts.first == 'users' && parts.length >= 2) {
      parts.replaceRange(0, 2, ['Home']);
    }
    return '$whose folder ${parts.join(' › ')}';
  }
}
