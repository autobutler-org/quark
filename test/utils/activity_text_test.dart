import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/activity_text.dart';

/// The audit log's sentences (#5448). Each has to read right from both
/// sides: to the account it was done to, and to an admin reading about
/// someone else.
void main() {
  String say(
    String action, {
    String actor = 'alex',
    String target = 'mom',
    String? self = 'mom',
    String scope = '',
  }) => ActivityText.sentence(
    action: action,
    actor: actor,
    target: target,
    self: self,
    scope: scope,
  );

  test('speaks to the account an event was done to', () {
    expect(say('account.promoted_admin'), 'alex made you an admin.');
    expect(say('account.demoted_admin'), 'alex removed you as an admin.');
    expect(say('account.disabled'), 'alex turned off your account.');
    expect(say('account.enabled'), 'alex turned your account back on.');
    expect(say('account.created'), 'alex created your account.');
    expect(say('account.approved'), 'alex approved your account request.');
    expect(say('account.apps_changed'), 'alex changed which apps you can use.');
  });

  test('names the account when an admin reads about someone else', () {
    expect(
      say('account.promoted_admin', self: 'sam'),
      'alex made mom an admin.',
    );
    expect(say('account.deleted', self: 'sam'), "alex deleted mom's account.");
    expect(
      say('account.denied', self: 'sam'),
      "alex denied mom's account request.",
    );
    expect(
      say('account.apps_changed', self: 'sam'),
      'alex changed which apps mom can use.',
    );
    expect(
      say('account.disabled', self: 'alex'),
      "You turned off mom's account.",
    );
  });

  test('a sign-in change names nobody, since whoever held the session or '
      'the phrase made it', () {
    expect(
      say('auth.password_changed', actor: 'mom'),
      'Your password was changed.',
    );
    expect(
      say('auth.recovery_completed', actor: 'mom'),
      'Your password was reset with the recovery phrase.',
    );
    expect(
      say('auth.recovery_key_rotated', actor: 'mom'),
      'Your recovery phrase was replaced.',
    );
    expect(
      say('auth.password_changed', actor: 'mom', self: 'alex'),
      "mom's password was changed.",
    );
  });

  test('reads the scope into the sentence', () {
    expect(
      say('group.member_added', scope: 'group:Parents'),
      'alex added you to the group Parents.',
    );
    expect(
      say('group.member_removed', scope: ''),
      'alex removed you from a group.',
    );
    expect(
      say('share_link.admin_revoked', scope: 'share_link:Vacation 2026'),
      'alex removed your public link for Vacation 2026.',
    );
    expect(
      say('path_access.admin_changed', scope: 'users/mom/Taxes/2026'),
      'alex changed who can open your folder Home › Taxes › 2026.',
    );
    expect(
      say('path_access.admin_changed', scope: 'Shared/Recipes', self: 'sam'),
      "alex changed who can open mom's folder Shared › Recipes.",
    );
    expect(
      say('path_access.admin_changed'),
      'alex changed who can open your files.',
    );
  });

  test('an event with no actor was the Quark, and a deleted target is '
      'someone', () {
    expect(
      say('account.enabled', actor: ''),
      'This Quark turned your account back on.',
    );
    expect(
      say('account.deleted', target: '', self: 'sam'),
      "alex deleted someone's account.",
    );
  });

  test('an action this app does not know still gets a true sentence', () {
    expect(say('break_glass.requested'), 'Something changed on your account.');
    expect(
      say('break_glass.requested', self: 'sam'),
      "Something changed on mom's account.",
    );
    expect(ActivityText.icon('break_glass.requested'), isNotNull);
  });
}
