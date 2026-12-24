import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const activeLink = GuestUploadLinkItem(
    id: 7,
    url: 'https://quark.local/u/abc123',
    folderPath: "users/bob/Photos/Guest uploads/Grandma's birthday",
    expiryText: 'Expires in 6 days',
    isExpired: false,
    uploadedCount: 3,
    maxUploads: 200,
    contributors: [
      GuestUploadContributor(name: 'Aunt Linda', photoCount: 2),
      GuestUploadContributor(photoCount: 1),
    ],
  );

  const expiredLink = GuestUploadLinkItem(
    id: 8,
    url: 'https://quark.local/u/old456',
    folderPath: "users/bob/Photos/Guest uploads/Grandma's birthday",
    expiryText: 'Expired',
    isExpired: true,
    uploadedCount: 0,
    maxUploads: 50,
  );

  testBothViewports('renders notice, controls, and link rows cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: GuestUploadSheet(
          defaultFolder: "users/bob/Photos/Guest uploads/Grandma's birthday",
          links: const [activeLink, expiredLink],
          onCreate: (_, _, _) async {},
          onCopy: (_) async {},
          onExtend: (_, _) {},
          onRevoke: (_) {},
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('guest_upload_notice')), findsOneWidget);
    expect(find.textContaining('only add photos and videos'), findsOneWidget);
    expect(find.byKey(const ValueKey('guest_upload_row_7')), findsOneWidget);
    expect(find.byKey(const ValueKey('guest_upload_row_8')), findsOneWidget);
    expect(find.textContaining('Aunt Linda (2)'), findsOneWidget);
    expect(find.textContaining('A guest (1)'), findsOneWidget);
    expect(find.text('Renew'), findsOneWidget);
    expect(find.text('Extend'), findsOneWidget);
  });

  testWidgets('submits chosen expiry, folder, and photo limit', (tester) async {
    ShareLinkExpiry? gotExpiry;
    String? gotFolder;
    GuestUploadLimit? gotLimit;

    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: GuestUploadSheet(
          defaultFolder: 'users/bob/Photos/Guest uploads/Party',
          links: const [],
          onCreate: (expiry, folder, limit) async {
            gotExpiry = expiry;
            gotFolder = folder;
            gotLimit = limit;
          },
          onCopy: (_) async {},
          onExtend: (_, _) {},
          onRevoke: (_) {},
        ),
      ),
      size: wideViewport,
    );

    expect(find.byKey(const ValueKey('guest_upload_empty')), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('guest_upload_expiry_thirtyDays')),
    );
    await tester.tap(find.byKey(const ValueKey('guest_upload_limit_fifty')));
    await tester.enterText(
      find.byKey(const ValueKey('guest_upload_folder_input')),
      'users/bob/Photos/Birthday',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('guest_upload_create')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guest_upload_create')));
    await tester.pumpAndSettle();

    expect(gotExpiry, ShareLinkExpiry.thirtyDays);
    expect(gotFolder, 'users/bob/Photos/Birthday');
    expect(gotLimit, GuestUploadLimit.fifty);
  });

  testWidgets('triggers extend and revoke callbacks', (tester) async {
    int? extendedId;
    ShareLinkExpiry? extendedExpiry;
    int? revokedId;

    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: GuestUploadSheet(
          links: const [activeLink],
          onCreate: (_, _, _) async {},
          onCopy: (_) async {},
          onExtend: (id, expiry) {
            extendedId = id;
            extendedExpiry = expiry;
          },
          onRevoke: (id) => revokedId = id,
        ),
      ),
      size: wideViewport,
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('guest_upload_extend_7')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guest_upload_extend_7')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('guest_upload_extend_7_thirtyDays')),
    );
    await tester.pumpAndSettle();
    expect(extendedId, 7);
    expect(extendedExpiry, ShareLinkExpiry.thirtyDays);

    await tester.ensureVisible(
      find.byKey(const ValueKey('guest_upload_revoke_7')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guest_upload_revoke_7')));
    await tester.pumpAndSettle();
    expect(revokedId, 7);
  });
}
