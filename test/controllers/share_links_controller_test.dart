import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/share_links_controller.dart';
import 'package:quark/models/share_link.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  ShareLink sampleLink({
    int id = 1,
    DateTime? expiresAt,
    bool expired = false,
    bool hasPassword = false,
    String createdByUsername = 'ada',
  }) => ShareLink(
    id: id,
    path: '/s/tok$id',
    deviceSerial: '',
    relPath: 'users/ada/beach.jpg',
    name: 'beach.jpg',
    isDir: false,
    hasPassword: hasPassword,
    expiresAt: expiresAt,
    expired: expired,
    createdAt: DateTime.utc(2026, 8, 1),
    lastAccessedAt: null,
    accessCount: 0,
    createdBy: 1,
    createdByUsername: createdByUsername,
  );

  test('formatShareLinkExpiry uses plain wording', () {
    final now = DateTime.utc(2026, 8, 1, 12);
    expect(
      formatShareLinkExpiry(expiresAt: null, expired: false, now: now),
      'Never expires',
    );
    expect(
      formatShareLinkExpiry(
        expiresAt: now.subtract(const Duration(minutes: 1)),
        expired: true,
        now: now,
      ),
      'Expired',
    );
    expect(
      formatShareLinkExpiry(
        expiresAt: now.add(const Duration(minutes: 30)),
        expired: false,
        now: now,
      ),
      'Expires in 30 minutes',
    );
    expect(
      formatShareLinkExpiry(
        expiresAt: now.add(const Duration(hours: 5)),
        expired: false,
        now: now,
      ),
      'Expires in 5 hours',
    );
    expect(
      formatShareLinkExpiry(
        expiresAt: now.add(const Duration(days: 7)),
        expired: false,
        now: now,
      ),
      'Expires in 7 days',
    );
  });

  test('loads, creates, extends, revokes, and reloads on event', () async {
    final now = DateTime.utc(2026, 8, 1, 12);
    final events = StreamController<FileEvent>.broadcast();
    addTearDown(events.close);

    var serverLinks = [
      sampleLink(
        id: 1,
        expiresAt: now.add(const Duration(days: 7)),
        createdByUsername: 'bob',
      ),
    ];
    var listCalls = 0;

    final controller = ShareLinksController(
      deviceSerial: '',
      relPath: 'users/ada/beach.jpg',
      selfUsername: 'ada',
      events: events.stream,
      resolveUrl: (path) => Uri.parse('https://quark.local$path'),
      listLinks: ({deviceSerial, relPath}) async {
        listCalls++;
        return List.of(serverLinks);
      },
      createLink:
          ({
            required deviceSerial,
            required relPath,
            required expiresInSeconds,
            password,
          }) async {
            final created = sampleLink(
              id: 2,
              expiresAt: expiresInSeconds == 0
                  ? null
                  : now.add(Duration(seconds: expiresInSeconds)),
              hasPassword: password != null && password.isNotEmpty,
            );
            serverLinks = [created, ...serverLinks];
            return created;
          },
      updateExpiry: ({required id, required expiresInSeconds}) async {
        final updated = sampleLink(
          id: id,
          expiresAt: expiresInSeconds == 0
              ? null
              : now.add(Duration(seconds: expiresInSeconds)),
        );
        serverLinks = [for (final l in serverLinks) l.id == id ? updated : l];
        return updated;
      },
      revokeLink: (id) async {
        serverLinks = serverLinks.where((l) => l.id != id).toList();
      },
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.links, hasLength(1));
    expect(controller.toItems(now: now).first.createdBy, 'bob');

    final created = await controller.create(
      expiry: ShareLinkExpiry.sevenDays,
      password: 'secret',
    );
    expect(created.error, isNull);
    expect(created.url, 'https://quark.local/s/tok2');
    expect(controller.links, hasLength(2));

    final extendErr = await controller.extend(2, ShareLinkExpiry.never);
    expect(extendErr, isNull);
    expect(controller.links.first.expiresAt, isNull);

    final revokeErr = await controller.revoke(1);
    expect(revokeErr, isNull);
    expect(controller.links.map((l) => l.id), [2]);

    // Receiving share_links_changed triggers a silent reload.
    events.add(const FileEvent(kind: 'share_links_changed', path: ''));
    await Future<void>.delayed(Duration.zero);
    expect(listCalls, 2);
  });
}
