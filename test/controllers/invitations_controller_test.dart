import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/invitations_controller.dart';
import 'package:quark/models/user_invitation.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  final fixedNow = DateTime.utc(2026, 6, 1, 12, 0);

  group('InvitationsController', () {
    test('loads, creates, formats QR link, and cancels invitations', () async {
      final stored = <UserInvitation>[];
      var nextId = 1;
      List<String>? lastAppsSent;

      final controller = InvitationsController(
        now: () => fixedNow,
        listInvitations: () async => List.of(stored),
        createInvitation:
            ({
              required String username,
              List<String>? apps,
              String? landingApp,
            }) async {
              lastAppsSent = apps;
              final id = nextId++;
              final expiresAt = fixedNow.add(const Duration(days: 7));
              stored.insert(
                0,
                UserInvitation(
                  id: id,
                  username: username,
                  apps: apps,
                  landingApp: landingApp,
                  expiresAt: expiresAt,
                  createdAt: fixedNow,
                ),
              );
              return CreatedInvitation(
                id: id,
                username: username,
                code: 'abcdefghijklmnopqrstuvwxyz234567',
                expiresAt: expiresAt,
                createdAt: fixedNow,
                hosts: const ['kitchen.local', '192.168.1.20'],
                quarkName: 'kitchen',
                apps: apps,
                landingApp: landingApp,
              );
            },
        cancelInvitation: (id) async {
          stored.removeWhere((inv) => inv.id == id);
        },
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.hasLoaded, isTrue);
      expect(controller.items, isEmpty);

      // Creating with default apps omits apps so the account follows defaults.
      final created = await controller.create(
        const InviteUserInput(
          username: 'grandma',
          apps: {GrantableApp.files, GrantableApp.photos},
        ),
        defaultApps: const {GrantableApp.files, GrantableApp.photos},
      );
      expect(created, isNotNull);
      expect(lastAppsSent, isNull);
      expect(controller.items, hasLength(1));
      expect(controller.items.single.username, 'grandma');
      expect(controller.items.single.expiresLabel, 'Expires in 7 days');

      final qr = controller.qrLinkFor(created!);
      expect(qr, startsWith('quark://app/invite?'));
      expect(qr, contains('kitchen.local'));

      final cancelErr = await controller.cancel(created.id);
      expect(cancelErr, isNull);
      expect(controller.items, isEmpty);
    });

    test('formats expiry in days, hours, minutes, and expired', () {
      expect(
        InvitationsController.formatExpiresIn(
          fixedNow.add(const Duration(days: 3, hours: 2)),
          now: fixedNow,
        ),
        'Expires in 3 days',
      );
      expect(
        InvitationsController.formatExpiresIn(
          fixedNow.add(const Duration(hours: 5)),
          now: fixedNow,
        ),
        'Expires in 5 hours',
      );
      expect(
        InvitationsController.formatExpiresIn(
          fixedNow.add(const Duration(minutes: 12)),
          now: fixedNow,
        ),
        'Expires in 12 minutes',
      );
      expect(
        InvitationsController.formatExpiresIn(
          fixedNow.subtract(const Duration(minutes: 1)),
          now: fixedNow,
        ),
        'Expired',
      );
    });
  });
}
