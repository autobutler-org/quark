import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _link = 'quark://app/add-quark?v=1&h=quark.local&c=abc';

Widget _panel({
  String? link = _link,
  Duration? remaining = const Duration(seconds: 95),
  bool isLoading = false,
  String? error,
  List<String>? log,
  bool withObtainium = false,
  bool withAndroidApk = false,
}) => SingleChildScrollView(
  child: Padding(
    padding: const EdgeInsets.all(16),
    child: ConnectPhonePanel(
      link: link,
      remaining: remaining,
      isLoading: isLoading,
      error: error,
      onNewCode: () => log?.add('new'),
      onInstallWithObtainium: withObtainium
          ? () => log?.add('obtainium')
          : null,
      onDownloadAndroidApk: withAndroidApk ? () => log?.add('apk') : null,
    ),
  ),
);

void main() {
  testBothViewports('shows the code, the time left and the warning', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _panel(), size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('connect_phone_qr')), findsOneWidget);
    expect(find.text('Works once, for 1:35 more.'), findsOneWidget);
    expect(
      find.textContaining('Only scan with your own phone'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('connect_phone_new_code')), findsNothing);
    expect(find.byKey(const ValueKey('connect_phone_obtainium')), findsNothing);
    expect(
      find.byKey(const ValueKey('connect_phone_android_apk')),
      findsNothing,
    );
  });

  testBothViewports(
    'shows Obtainium and Android APK actions when callbacks are given',
    (tester, size) async {
      await pumpAt(
        tester,
        _panel(withObtainium: true, withAndroidApk: true),
        size: size,
      );

      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);
      await expectTapTargetGuidelines(tester);
      expect(
        find.byKey(const ValueKey('connect_phone_obtainium')),
        findsOneWidget,
      );
      expect(find.text('Add to Obtainium'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('connect_phone_android_apk')),
        findsOneWidget,
      );
      expect(find.text('Download Android APK'), findsOneWidget);
    },
  );

  testWidgets('shows only the install actions whose callbacks are given', (
    tester,
  ) async {
    await pumpAt(tester, _panel(withObtainium: true));
    expect(
      find.byKey(const ValueKey('connect_phone_obtainium')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('connect_phone_android_apk')),
      findsNothing,
    );

    await pumpAt(tester, _panel(withAndroidApk: true));
    expect(find.byKey(const ValueKey('connect_phone_obtainium')), findsNothing);
    expect(
      find.byKey(const ValueKey('connect_phone_android_apk')),
      findsOneWidget,
    );
  });

  testWidgets('invokes Obtainium and Android APK install callbacks', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _panel(log: log, withObtainium: true, withAndroidApk: true),
    );

    await tester.tap(find.byKey(const ValueKey('connect_phone_obtainium')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('connect_phone_android_apk')));
    await tester.pump();

    expect(log, ['obtainium', 'apk']);
  });

  testBothViewports('takes the code away once it runs out', (
    tester,
    size,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _panel(remaining: Duration.zero, log: log),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('connect_phone_qr')), findsNothing);
    expect(find.text('This code has run out.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connect_phone_new_code')));
    expect(log, ['new']);
  });

  testWidgets('shows a loader while the first code is on its way', (
    tester,
  ) async {
    await pumpAt(tester, _panel(link: null, remaining: null, isLoading: true));

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('connect_phone_qr')), findsNothing);
    expect(find.byKey(const ValueKey('connect_phone_new_code')), findsNothing);
  });

  testWidgets('shows the error it is given and lets the user try again', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _panel(
        link: null,
        remaining: null,
        error: 'Couldn’t make a code.',
        log: log,
      ),
    );

    expect(find.text('Couldn’t make a code.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('connect_phone_new_code')));
    expect(log, ['new']);
  });
}
