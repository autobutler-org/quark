import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/remote_access_measure_controller.dart';
import 'package:quark/utils/remote_access_measure.dart';
import 'package:quark/utils/remote_access_measure_config.dart';
import 'package:quark/widgets/settings/remote_access_measure_card.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #4469: the connection check card on Settings › This device.
void main() {
  RemoteAccessMeasureController controller({
    List<RemoteAccessMeasurement> saved = const [],
    void Function()? onLoad,
  }) => RemoteAccessMeasureController(
    timeDownload:
        ({int bytes = RemoteAccessMeasureConfig.downloadBytes}) async =>
            MeasureDownload(
              bytes: bytes,
              toHeaders: const Duration(milliseconds: 4),
              body: const Duration(milliseconds: 300),
            ),
    peerStatus: () async => throw StateError('not asked at home'),
    ping: ({int count = 5}) async => throw StateError('not asked at home'),
    loadSaved: () async {
      onLoad?.call();
      return saved;
    },
    save: (_) async {},
    mode: () => ConnectionMode.local,
    hasNode: () => true,
    isAdmin: () => false,
    now: () => DateTime(2026, 12, 24, 9, 41),
  );

  Future<void> pump(WidgetTester tester, RemoteAccessMeasureController c) =>
      tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
          home: Scaffold(
            body: SingleChildScrollView(
              child: RemoteAccessMeasureCard(
                appVersion: '1.4.0 (52)',
                controller: c,
              ),
            ),
          ),
        ),
      );

  testWidgets('opening it reads the saved results once', (tester) async {
    var loads = 0;
    final c = controller(
      onLoad: () => loads++,
      saved: [
        RemoteAccessMeasurement(
          network: MeasureNetwork.mobileData,
          route: MeasureRoute.relayed,
          answerMs: 96,
          bytes: RemoteAccessMeasureConfig.downloadBytes,
          downloadMs: 14000,
          at: DateTime(2026, 12, 20, 12, 5),
        ),
      ],
    );
    addTearDown(c.dispose);
    await pump(tester, c);
    expect(loads, 0);
    expect(find.byKey(const ValueKey('remote_access_measure')), findsNothing);

    final fold = find.byKey(const ValueKey('remote_access_measure_card'));
    await tester.tap(fold);
    await tester.pumpAndSettle();

    expect(loads, 1);
    expect(
      find.byKey(const ValueKey('remote_access_measure_reading_mobile_data')),
      findsOneWidget,
    );
    expect(find.text('Through a helper server'), findsOneWidget);

    await tester.tap(find.text('Connection speed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connection speed'));
    await tester.pumpAndSettle();
    expect(loads, 1);
  });

  testWidgets('runs a check and shows it in plain words', (tester) async {
    final c = controller();
    addTearDown(c.dispose);
    await pump(tester, c);
    await tester.tap(find.byKey(const ValueKey('remote_access_measure_card')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('remote_access_measure_empty')),
      findsOneWidget,
    );
    // At home, nobody has to say so.
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(
              const ValueKey('remote_access_measure_network_home_wifi'),
            ),
          )
          .selected,
      isTrue,
    );

    await tester.tap(find.byKey(const ValueKey('remote_access_measure_run')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('remote_access_measure_reading_home_wifi')),
      findsOneWidget,
    );
    expect(find.text('On your home network'), findsOneWidget);
    expect(find.text('Answers quickly (4 ms).'), findsOneWidget);
    expect(
      find.text('About 280 Mbps. Fast: good for everything, video included.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
