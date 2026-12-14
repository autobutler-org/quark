import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/display_sign_in_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('approves the code it was opened with, once', () async {
    final approved = <String>[];
    final c = DisplaySignInController(
      code: ' abc234 ',
      approve: (code, {unlock = false}) async => approved.add(code),
    );
    addTearDown(c.dispose);
    expect(c.status, DisplaySignInStatus.ready);

    final first = c.approve();
    expect(c.status, DisplaySignInStatus.approving);
    await c.approve(); // ignored while the first is in flight
    await first;

    expect(c.status, DisplaySignInStatus.done);
    expect(c.error, isNull);
    expect(approved, ['abc234']);

    await c.approve(); // ignored once done
    expect(approved, ['abc234']);
  });

  // #4722: a screen already signed in asks to be unlocked, not signed in.
  test('approves an unlock code as an unlock', () async {
    final unlocks = <bool>[];
    final c = DisplaySignInController(
      code: 'abc234',
      unlock: true,
      approve: (_, {unlock = false}) async => unlocks.add(unlock),
    );
    addTearDown(c.dispose);

    await c.approve();

    expect(c.status, DisplaySignInStatus.done);
    expect(unlocks, [true]);
  });

  test('keeps the failure for the page to phrase', () async {
    final c = DisplaySignInController(
      code: 'abc234',
      approve: (_, {unlock = false}) async =>
          throw const MessageException(Errors.displayCodeExpired),
    );
    addTearDown(c.dispose);

    await c.approve();

    expect(c.status, DisplaySignInStatus.failed);
    expect(
      Errors.message(c.error, 'sign in the screen'),
      Errors.displayCodeExpired,
    );
  });

  test('an address with no code says to scan the screen', () async {
    var called = false;
    final c = DisplaySignInController(
      code: null,
      approve: (_, {unlock = false}) async => called = true,
    );
    addTearDown(c.dispose);

    expect(c.status, DisplaySignInStatus.failed);
    expect(
      Errors.message(c.error, 'sign in the screen'),
      Errors.displayCodeMissing,
    );
    await c.approve();
    expect(called, isFalse);
  });

  // #3438: whether the screen may be shared, for the prompt's wording.
  test(
    'reads whether screens are shared, and stays unshared on failure',
    () async {
      final shared = DisplaySignInController(
        code: 'abc234',
        approve: (_, {unlock = false}) async {},
        readShared: () async => true,
      );
      addTearDown(shared.dispose);
      expect(shared.shared, isFalse);
      await shared.load();
      expect(shared.shared, isTrue);

      final failing = DisplaySignInController(
        code: 'abc234',
        approve: (_, {unlock = false}) async {},
        readShared: () async => throw const ApiException(500),
      );
      addTearDown(failing.dispose);
      await failing.load();
      expect(failing.shared, isFalse);
    },
  );
}
