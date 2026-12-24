import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/guest_upload_controller.dart';
import 'package:quark/models/guest_upload_link.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/photos/guest_upload_sheet_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  testWidgets('opens sheet, creates a link, and confirms revocation', (
    tester,
  ) async {
    final events = StreamController<FileEvent>.broadcast();
    addTearDown(events.close);
    var revoked = false;
    final links = <GuestUploadLink>[];

    final controller = GuestUploadController(
      albumId: 7,
      events: events.stream,
      resolveUrl: (path) => Uri.parse('https://home.quark$path'),
      listLinks: (_) async => GuestUploadLinksResult(
        albumId: 7,
        defaultFolder: "users/bob/Photos/Guest uploads/Grandma's birthday",
        items: List.of(links),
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
            final link = GuestUploadLink(
              id: 55,
              albumId: 7,
              path: '/u/created-tok',
              deviceSerial: '',
              relPath:
                  relPath ??
                  "users/bob/Photos/Guest uploads/Grandma's birthday",
              expiresAt: DateTime.now().add(
                Duration(seconds: expiresInSeconds),
              ),
              expired: false,
              createdAt: DateTime.now(),
              lastAccessedAt: null,
              maxUploads: maxUploads ?? 200,
              maxBytes: 4 << 30,
              uploadedCount: 0,
              uploadedBytes: 0,
            );
            links.add(link);
            return link;
          },
      updateExpiry: (_, {required linkId, required expiresInSeconds}) async =>
          links.first,
      revokeLink: (_, {required linkId}) async {
        revoked = true;
        links.removeWhere((l) => l.id == linkId);
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showGuestUploadSheet(
                context,
                albumId: 7,
                albumName: "Grandma's birthday",
                controller: controller,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(
      find.text("Guest upload link for Grandma's birthday"),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('guest_upload_empty')), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('guest_upload_create')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guest_upload_create')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('guest_upload_row_55')), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('guest_upload_revoke_55')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guest_upload_revoke_55')));
    await tester.pumpAndSettle();

    // Confirmation dialog explains photos already added stay.
    expect(find.text('Remove this upload link?'), findsOneWidget);
    expect(
      find.textContaining('Photos already added will stay'),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('revoke_guest_upload_link_confirm')),
    );
    await tester.pumpAndSettle();

    expect(revoked, isTrue);
    expect(find.byKey(const ValueKey('guest_upload_empty')), findsOneWidget);
  });

  test('Errors.guestUpload maps guest upload status codes cleanly', () {
    expect(
      Errors.guestUpload(const ApiException(403), 'create the upload link'),
      contains('owner of a regular photo album'),
    );
    expect(
      Errors.guestUpload(const ApiException(410), 'open the upload link'),
      contains('expired'),
    );
    expect(
      Errors.guestUpload(const ApiException(413), 'upload photo'),
      contains('photo or storage limit'),
    );
    expect(
      Errors.guestUpload(const ApiException(415), 'upload photo'),
      contains('Only photos and videos'),
    );
    expect(
      Errors.guestUpload(const ApiException(429), 'upload photo'),
      contains('Too many requests'),
    );
  });
}
