import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/remote_access_controller.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/connection_service_card.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #5660: an admin moves the Quark to another connection service.
void main() {
  Finder key(String name) => find.byKey(ValueKey(name));

  late List<(RemoteAccessMode, String?)> sent;
  late List<Uri> opened;
  Object? failure;

  Future<void> pump(WidgetTester tester, RemoteAccessStatus status) async {
    sent = [];
    opened = [];
    failure = null;
    final controller = RemoteAccessController(
      getStatus: () async => status,
      configure:
          ({
            required RemoteAccessMode mode,
            String? controlUrl,
            String? provisioningUrl,
            String? authKey,
          }) async {
            sent.add((mode, controlUrl));
            if (failure case final failure?) throw failure;
            return RemoteAccessStatus(
              enabled: true,
              connected: true,
              mode: mode,
              controlUrl: controlUrl,
            );
          },
    );
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) => ConnectionServiceCard(
                controller: controller,
                openSignIn: opened.add,
              ),
            ),
          ),
        ),
      ),
    );
  }

  const standard = RemoteAccessStatus(
    enabled: true,
    connected: true,
    mode: RemoteAccessMode.autobutler,
    controlUrl: 'https://quark.ts.autobutler.org',
  );

  testWidgets('switches, and a failure keeps the dialog open', (tester) async {
    await pump(tester, standard);
    failure = ApiException(500, 'switch');
    await tester.tap(key('connection_service_switch'));
    await tester.pumpAndSettle();
    await tester.enterText(
      key('connection_service_address'),
      'connect.example.org',
    );
    await tester.pump();
    await tester.tap(key('connection_service_confirm'));
    await tester.pumpAndSettle();
    expect(find.text(Errors.connectionService(failure)), findsOneWidget);

    failure = null;
    await tester.tap(key('connection_service_confirm'));
    await tester.pumpAndSettle();
    expect(find.byType(ConnectionServiceDialog), findsNothing);
    expect(sent, [
      (RemoteAccessMode.customHeadscale, 'https://connect.example.org'),
      (RemoteAccessMode.customHeadscale, 'https://connect.example.org'),
    ]);
    expect(find.text('connect.example.org'), findsOneWidget);
  });

  testWidgets('goes back to the standard service once confirmed', (
    tester,
  ) async {
    await pump(
      tester,
      const RemoteAccessStatus(
        enabled: true,
        connected: true,
        mode: RemoteAccessMode.customTailnet,
      ),
    );
    await tester.tap(key('connection_service_standard'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    await tester.tap(key('connection_service_standard_confirm'));
    await tester.pumpAndSettle();
    expect(sent, [(RemoteAccessMode.autobutler, null)]);
  });

  testWidgets('opens only a web page to sign the Quark in', (tester) async {
    const page = 'https://login.example.org/a/1';
    await pump(
      tester,
      const RemoteAccessStatus(
        enabled: true,
        connected: true,
        mode: RemoteAccessMode.customTailnet,
        authUrl: page,
      ),
    );
    await tester.tap(key('connection_service_sign_in'));
    expect(opened, [Uri.parse(page)]);

    await pump(
      tester,
      const RemoteAccessStatus(
        enabled: true,
        connected: true,
        mode: RemoteAccessMode.customTailnet,
        authUrl: 'tel:123',
      ),
    );
    await tester.pump();
    expect(key('connection_service_sign_in'), findsNothing);
  });
}
