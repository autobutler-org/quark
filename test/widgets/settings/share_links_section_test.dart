import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/share_links_controller.dart';
import 'package:quark/models/share_link.dart';
import 'package:quark/widgets/settings/share_links_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  testWidgets('lists links, extends, and confirms before revoking', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    var links = [
      ShareLink(
        id: 7,
        path: '/s/tok7',
        deviceSerial: '',
        relPath: 'users/ada/Photos',
        name: 'Photos',
        isDir: true,
        hasPassword: false,
        expiresAt: now.add(const Duration(days: 7)),
        expired: false,
        createdAt: now,
        lastAccessedAt: null,
        accessCount: 1,
        createdBy: 1,
        createdByUsername: 'ada',
      ),
    ];
    final extended = <int>[];
    final revoked = <int>[];

    final controller = ShareLinksController(
      selfUsername: 'ada',
      events: const Stream.empty(),
      resolveUrl: (path) => Uri.parse('https://quark.local$path'),
      listLinks: ({deviceSerial, relPath}) async => List.of(links),
      updateExpiry: ({required id, required expiresInSeconds}) async {
        extended.add(expiresInSeconds);
        links = [
          for (final l in links)
            l.id == id
                ? ShareLink(
                    id: l.id,
                    path: l.path,
                    deviceSerial: l.deviceSerial,
                    relPath: l.relPath,
                    name: l.name,
                    isDir: l.isDir,
                    hasPassword: l.hasPassword,
                    expiresAt: null,
                    expired: false,
                    createdAt: l.createdAt,
                    lastAccessedAt: l.lastAccessedAt,
                    accessCount: l.accessCount,
                    createdBy: l.createdBy,
                    createdByUsername: l.createdByUsername,
                  )
                : l,
        ];
        return links.first;
      },
      revokeLink: (id) async {
        revoked.add(id);
        links = links.where((l) => l.id != id).toList();
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ShareLinksSection(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Photos'), findsOneWidget);
    expect(find.text('Expires in 7 days'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('share_link_extend_7')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('share_link_extend_7_never')));
    await tester.pumpAndSettle();
    expect(extended, [0]);
    expect(find.text('Never expires'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('share_link_revoke_7')));
    await tester.pumpAndSettle();
    expect(find.text('Remove share link for Photos?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('revoke_share_link_confirm')));
    await tester.pumpAndSettle();
    expect(revoked, [7]);
    expect(find.text('Photos'), findsNothing);
  });
}
