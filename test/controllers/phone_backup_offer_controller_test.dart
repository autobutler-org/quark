import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_prefs.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_phone_backup.dart';

/// Offering phone backup after a sign-in and in Photos (#5571).
void main() {
  late FakePhoneBackup backup;
  late PhoneBackupAccount? account;
  late ValueNotifier<int> signIns;
  late ValueNotifier<int> accountChanges;
  late bool demo;
  late bool hasPhotos;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backup = FakePhoneBackup();
    account = (key: 'quark-ada', home: '/users/ada');
    signIns = ValueNotifier(0);
    accountChanges = ValueNotifier(0);
    demo = false;
    hasPhotos = true;
  });

  PhoneBackupOfferController build() {
    final controller = PhoneBackupOfferController(
      backup: backup,
      account: () => account,
      accountChanges: accountChanges,
      signIns: signIns,
      isDemo: () => demo,
      hasPhotosApp: () => hasPhotos,
    )..start();
    addTearDown(controller.dispose);
    return controller;
  }

  Future<void> signIn() async {
    signIns.value++;
    await pumpEventQueue();
  }

  test('a sign-in is offered backup once', () async {
    final controller = build();
    await signIn();
    expect(controller.isOfferDue.value, isTrue);

    await controller.markOffered();
    expect(controller.isOfferDue.value, isFalse);

    await signIn();
    expect(controller.isOfferDue.value, isFalse);
  });

  test('the answer is remembered after a restart, for that account', () async {
    final first = build();
    await signIn();
    await first.markOffered();

    final second = build();
    await signIn();
    expect(second.isOfferDue.value, isFalse);

    account = (key: 'quark-grace', home: '/users/grace');
    await signIn();
    expect(second.isOfferDue.value, isTrue);
  });

  test('a launch on a stored session shows only the card', () async {
    final controller = build();
    await pumpEventQueue();

    expect(controller.isOfferDue.value, isFalse);
    expect(controller.showsCard, isTrue);
  });

  test('an offer answered before it was read still counts', () async {
    final controller = build();
    signIns.value++;
    await controller.markOffered();
    await pumpEventQueue();

    expect(controller.isOfferDue.value, isFalse);
    expect((await PhoneBackupPrefs.loadOffer('quark-ada')).offered, isTrue);
  });

  test('nothing is offered with backup already on', () async {
    backup.stored = const PhoneBackupSettings(enabled: true);
    final controller = build();
    await signIn();

    expect(controller.isOfferDue.value, isFalse);
    expect(controller.showsCard, isFalse);
  });

  test('nothing is offered in Demo mode', () async {
    demo = true;
    final controller = build();
    await signIn();

    expect(controller.isOfferDue.value, isFalse);
    expect(controller.showsCard, isFalse);
  });

  test('nothing is offered off a phone', () async {
    backup.supported = false;
    final controller = build();
    await signIn();

    expect(controller.isOfferDue.value, isFalse);
    expect(controller.showsCard, isFalse);
  });

  test('the offer waits until the account is known to hold Photos', () async {
    hasPhotos = false;
    final controller = build();
    await signIn();
    expect(controller.isOfferDue.value, isFalse);
    expect(controller.showsCard, isFalse);

    hasPhotos = true;
    accountChanges.value++;
    expect(controller.isOfferDue.value, isTrue);
    expect(controller.showsCard, isTrue);
  });

  test('signing out drops an offer not yet shown', () async {
    final controller = build();
    await signIn();
    account = null;
    accountChanges.value++;

    expect(controller.isOfferDue.value, isFalse);
    expect(controller.showsCard, isFalse);
  });

  test('a dismissed card stays away after a restart', () async {
    final first = build();
    await pumpEventQueue();
    await first.dismissCard();
    expect(first.showsCard, isFalse);

    final second = build();
    await pumpEventQueue();
    expect(second.showsCard, isFalse);
  });

  test('turning backup on takes the card away', () async {
    final controller = build();
    await pumpEventQueue();
    expect(backup.settings.enabled, isFalse);

    await controller.turnOn(
      pick: (_, _, _) async => null,
      askMobileData: () async => false,
    );

    expect(controller.isEnabled, isTrue);
    expect(controller.showsCard, isFalse);
    expect(controller.statusText, isNotNull);
    expect(controller.error, isNull);
  });

  test('a phone that refuses its photos leaves the card, saying so', () async {
    backup.access = PhoneBackupAccess.denied;
    final controller = build();
    await pumpEventQueue();

    await controller.turnOn(
      pick: (_, _, _) async => null,
      askMobileData: () async => false,
    );

    expect(controller.showsCard, isTrue);
    expect(controller.isTurningOn, isFalse);
    expect(
      Errors.message(controller.error, 'turn on photo backup'),
      PhoneBackupText.noAccess,
    );
  });
}
