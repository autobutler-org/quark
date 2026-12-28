import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/remote_access_banner.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

class _FakeConnection extends ConnectionController {
  _FakeConnection() : super(activeHostChanges: ChangeNotifier());

  bool ready = false;
  bool unreachable = false;
  bool tooOld = false;
  String? failure;
  int updates = 0;

  @override
  bool get remoteAccessUpdateReady => ready;

  @override
  bool get quarkTooOld => tooOld;

  @override
  bool get connectionServiceUnreachable => unreachable;

  @override
  Future<String?> updateRemoteAccess() async {
    updates++;
    return failure;
  }
}

/// #5660: what a phone away from home says about its connection service.
void main() {
  Future<_FakeConnection> pump(
    WidgetTester tester,
    Size size,
    void Function(_FakeConnection) set,
  ) async {
    setViewport(tester, size);
    final connection = _FakeConnection();
    addTearDown(connection.dispose);
    set(connection);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(children: [RemoteAccessBanner(controller: connection)]),
        ),
      ),
    );
    return connection;
  }

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('offers the update and says why it failed '
        '(${size.width})', (tester) async {
      final connection = await pump(
        tester,
        size,
        (c) => c
          ..ready = true
          ..failure = Errors.deviceRemoteAccessDidNotStart(),
      );
      expect(tester.takeException(), isNull);
      expect(RemoteAccessBanner.isNeeded(connection), isTrue);
      await tester.tap(find.text('Update remote access now'));
      await tester.pump();
      expect(connection.updates, 1);
      expect(find.text(connection.failure!), findsOneWidget);
    });

    testWidgets('says the service is gone and what to do at home '
        '(${size.width})', (tester) async {
      await pump(tester, size, (c) => c.unreachable = true);
      expect(tester.takeException(), isNull);
      expect(find.text(Errors.connectionServiceUnreachable), findsOneWidget);
    });

    testWidgets('says a Quark too old for the app needs an update '
        '(${size.width})', (tester) async {
      final connection = await pump(tester, size, (c) => c.tooOld = true);
      expect(tester.takeException(), isNull);
      expect(RemoteAccessBanner.isNeeded(connection), isTrue);
      expect(find.text(Errors.quarkTooOldForApp), findsOneWidget);
    });
  }

  testWidgets('takes no space when there is nothing to say', (tester) async {
    final connection = await pump(tester, const Size(360, 640), (_) {});
    expect(RemoteAccessBanner.isNeeded(connection), isFalse);
    expect(tester.getSize(find.byType(RemoteAccessBanner)).height, 0);
  });
}
