import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/host_manager.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/text_scale.dart';
import '../support/secure_storage.dart';

/// #2276: a right-click on a saved Quark in Settings opens the menu its
/// three-dot button does.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  List<String> entries(WidgetTester tester) => tester
      .widgetList<Text>(
        find.descendant(
          of: find.byType(PopupMenuItem<int>),
          matching: find.byType(Text),
        ),
      )
      .map((t) => t.data!)
      .toList();

  testWidgets('a right-click on a Quark opens Edit and Remove', (tester) async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': 'https://home.local'},
        {'name': 'Cabin', 'hostAddress': 'https://cabin.local'},
      ]),
    });
    await AppSettings.instance.load();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: HostManager())),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('host_menu_1')));
    await tester.pumpAndSettle();
    final fromButton = entries(tester);
    await tester.tapAt(const Offset(5, 590));
    await tester.pumpAndSettle();

    await tester.tapAt(
      tester.getCenter(find.text('Cabin')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();

    expect(entries(tester), fromButton);
    expect(fromButton, ['Edit', 'Remove']);
    expect(
      find.byKey(const ValueKey('host_action_remove_1')),
      findsOneWidget,
      reason: 'the menu is for the row that was clicked',
    );

    // #5731: a phone has no right-click.
    await tester.tapAt(const Offset(5, 590));
    await tester.pumpAndSettle();
    expect(entries(tester), isEmpty);
    await tester.longPress(find.text('Cabin'));
    await tester.pumpAndSettle();
    expect(entries(tester), fromButton);
  });
  // #4543: a Quark whose support ID is cached offers it from its menu, read
  // from the device, and one without a cache does not.
  testWidgets('Support info shows the cached support ID', (tester) async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': 'https://home.local'},
        {
          'name': 'Cabin',
          'hostAddress': 'https://cabin.local',
          'remoteAddress': 'http://100.64.0.7:80',
          'household': 'household-0123456789abcdef',
          'nodeName': 'quark-abcd1234',
        },
      ]),
    });
    await AppSettings.instance.load();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: HostManager())),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('host_menu_0')));
    await tester.pumpAndSettle();
    expect(entries(tester), ['Edit', 'Remove']);
    await tester.tapAt(const Offset(5, 590));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('host_menu_1')));
    await tester.pumpAndSettle();
    expect(entries(tester), ['Edit', 'Support info', 'Remove']);
    await tester.tap(find.byKey(const ValueKey('host_action_support_info_1')));
    await tester.pumpAndSettle();

    expect(find.text('household-0123456789abcdef'), findsOneWidget);
    expect(find.text('quark-abcd1234'), findsOneWidget);
    expect(find.text('http://100.64.0.7:80'), findsOneWidget);
    expect(find.byKey(const ValueKey('support_info_copy_all')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('support_info_close')));
    await tester.pumpAndSettle();
    expect(find.byType(SupportInfoDialog), findsNothing);
  });

  // #2603, #2605, #2606: each saved Quark is a radio a screen reader names,
  // and the list survives 200% text.
  testLargeText('every Quark is a labeled radio', (tester, _) async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': 'https://home.local'},
        {'name': 'Cabin', 'hostAddress': 'https://cabin.local'},
      ]),
    });
    await AppSettings.instance.load();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: HostManager(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(
      tester.getSemantics(
        find.descendant(
          of: find.byKey(const ValueKey('host_row_1')),
          matching: find.byType(ListTile),
        ),
      ),
      isSemantics(
        label: 'Cabin\nhttps://cabin.local',
        isInMutuallyExclusiveGroup: true,
        hasCheckedState: true,
        isChecked: false,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });
}
