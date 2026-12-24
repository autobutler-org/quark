import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/guest_upload_controller.dart';
import 'package:quark/models/guest_upload_link.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

GuestUploadLink _makeLink({
  int id = 1,
  String token = 'tok1',
  DateTime? expiresAt,
  bool expired = false,
  int uploadedCount = 0,
  int maxUploads = 200,
  List<GuestUploadContributorRecord> contributors = const [],
}) => GuestUploadLink(
  id: id,
  albumId: 42,
  path: '/u/$token',
  deviceSerial: '',
  relPath: "users/bob/Photos/Guest uploads/Grandma's birthday",
  expiresAt: expiresAt,
  expired: expired,
  createdAt: DateTime.utc(2026, 8, 1),
  lastAccessedAt: null,
  maxUploads: maxUploads,
  maxBytes: 4 << 30,
  uploadedCount: uploadedCount,
  uploadedBytes: uploadedCount * 1024,
  contributors: contributors,
);

void main() {
  test('loads links, maps items, and refreshes on events', () async {
    final events = StreamController<FileEvent>.broadcast();
    addTearDown(events.close);

    var loads = 0;
    final controller = GuestUploadController(
      albumId: 42,
      events: events.stream,
      resolveUrl: (path) => Uri.parse('https://home.quark$path'),
      listLinks: (_) async {
        loads++;
        return GuestUploadLinksResult(
          albumId: 42,
          defaultFolder: "users/bob/Photos/Guest uploads/Grandma's birthday",
          items: [
            _makeLink(
              id: 10,
              token: 'abc',
              expiresAt: DateTime.utc(2026, 8, 8, 12),
              uploadedCount: 2,
              contributors: const [
                GuestUploadContributorRecord(
                  name: 'Aunt Linda',
                  photoCount: 2,
                  totalBytes: 2048,
                ),
              ],
            ),
          ],
        );
      },
      createLink:
          (
            _, {
            required expiresInSeconds,
            deviceSerial,
            relPath,
            maxUploads,
            maxBytes,
          }) async => _makeLink(),
      updateExpiry: (_, {required linkId, required expiresInSeconds}) async =>
          _makeLink(id: linkId),
      revokeLink: (_, {required linkId}) async {},
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.hasLoaded, isTrue);
    expect(controller.defaultFolder, contains("Grandma's birthday"));
    final items = controller.toItems(now: DateTime.utc(2026, 8, 2, 12));
    expect(items, hasLength(1));
    expect(items.single.url, 'https://home.quark/u/abc');
    expect(items.single.expiryText, 'Expires in 6 days');
    expect(items.single.contributors.single.displayName, 'Aunt Linda');

    events.add(const FileEvent(kind: 'share_links_changed', path: ''));
    await Future<void>.delayed(Duration.zero);
    expect(loads, 2);
  });

  test('creates, extends, and revokes guest upload links', () async {
    final events = StreamController<FileEvent>.broadcast();
    addTearDown(events.close);

    int? createdExpiry;
    String? createdFolder;
    int? createdMaxUploads;
    int? extendedExpiry;
    int? revokedId;

    final controller = GuestUploadController(
      albumId: 42,
      events: events.stream,
      resolveUrl: (path) => Uri.parse('https://home.quark$path'),
      listLinks: (_) async => const GuestUploadLinksResult(
        albumId: 42,
        defaultFolder: 'users/bob/Photos/Guest uploads/Party',
        items: [],
      ),
      createLink:
          (
            _, {
            required expiresInSeconds,
            deviceSerial,
            relPath,
            maxUploads,
            maxBytes,
          }) async {
            createdExpiry = expiresInSeconds;
            createdFolder = relPath;
            createdMaxUploads = maxUploads;
            return _makeLink(
              id: 99,
              token: 'new-token',
              maxUploads: maxUploads ?? 200,
            );
          },
      updateExpiry: (_, {required linkId, required expiresInSeconds}) async {
        extendedExpiry = expiresInSeconds;
        return _makeLink(id: linkId, token: 'new-token', expiresAt: null);
      },
      revokeLink: (_, {required linkId}) async {
        revokedId = linkId;
      },
    );
    addTearDown(controller.dispose);

    final created = await controller.create(
      expiry: ShareLinkExpiry.sevenDays,
      relPath: 'users/bob/Photos/Party',
      limit: GuestUploadLimit.fifty,
    );
    expect(created.error, isNull);
    expect(created.url, 'https://home.quark/u/new-token');
    expect(createdExpiry, ShareLinkExpiry.sevenDays.seconds);
    expect(createdFolder, 'users/bob/Photos/Party');
    expect(createdMaxUploads, 50);
    expect(controller.links, hasLength(1));

    final extErr = await controller.extend(99, ShareLinkExpiry.never);
    expect(extErr, isNull);
    expect(extendedExpiry, 0);

    final revErr = await controller.revoke(99);
    expect(revErr, isNull);
    expect(revokedId, 99);
    expect(controller.links, isEmpty);
  });
}
