// cspell:ignore EFGH IJKL MNOP
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:quark/controllers/household_sheet_controller.dart';
import 'package:quark/models/hostname_status.dart';
import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/calendar/calendar_print_dialog_host.dart'
    show PrintPdfFn;
import 'package:quark/widgets/users/household_sheet_dialog_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings › People's Print household sheet dialog host (#5224).
void main() {
  const connectInfo = QuarkConnectInfo(
    homeAddress: 'https://miller.local',
    fingerprint: 'ABCD-EFGH-IJKL-MNOP',
    pairingLink: 'https://miller.local/connect?id=ABCD-EFGH-IJKL-MNOP',
  );

  /// Geist from the package, as the app bundles it.
  Future<pw.ThemeData> geist() async {
    pw.Font font(String cut) => pw.Font.ttf(
      ByteData.sublistView(
        File('packages/quark_widgets/fonts/Geist-$cut.ttf').readAsBytesSync(),
      ),
    );
    return pw.ThemeData.withFont(base: font('Regular'), bold: font('Bold'));
  }

  Future<HouseholdSheetController> pump(
    WidgetTester tester, {
    required List<String> adminUsernames,
    required PrintPdfFn printPdf,
    Future<QuarkConnectInfo> Function()? getConnectInfo,
    VoidCallback? onNameSecondAdult,
  }) async {
    final controller = HouseholdSheetController(
      adminUsernames: adminUsernames,
      getConnectInfo: getConnectInfo ?? () async => connectInfo,
      getHostname: () async => const HostnameStatus(
        available: true,
        hostname: 'miller',
        advertisedHostname: 'miller',
      ),
      loadTheme: geist,
      printPdf: printPdf,
      clock: () => DateTime(2026, 12, 23),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => HouseholdSheetDialogHost(
                  adminUsernames: adminUsernames,
                  controller: controller,
                  onNameSecondAdult: onNameSecondAdult,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('prints a one-page PDF with Geist fonts and closes', (
    tester,
  ) async {
    final printed = <(String, Uint8List)>[];
    await pump(
      tester,
      adminUsernames: const ['ada', 'bob'],
      printPdf: (build, name) async =>
          printed.add((name, await build(PdfPageFormat.a4))),
    );

    expect(
      find.byKey(const ValueKey('household_sheet_one_admin_notice')),
      findsNothing,
    );
    await tester.enterText(
      find.byKey(const ValueKey('household_sheet_quark_location')),
      'Study shelf',
    );
    await tester.pump();

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('household_sheet_print')));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpAndSettle();

    expect(printed, hasLength(1));
    expect(printed.single.$1, 'Household sheet - miller');
    expect(String.fromCharCodes(printed.single.$2.take(4)), '%PDF');
    expect(find.byType(HouseholdSheetDialogHost), findsNothing);
  });

  testWidgets(
    'with one admin shows notice and Name a second adult closes dialog',
    (tester) async {
      var namedSecondAdult = 0;
      await pump(
        tester,
        adminUsernames: const ['ada'],
        printPdf: (_, _) async {},
        onNameSecondAdult: () => namedSecondAdult++,
      );

      expect(
        find.byKey(const ValueKey('household_sheet_one_admin_notice')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('household_sheet_name_second_adult')),
      );
      await tester.pumpAndSettle();

      expect(namedSecondAdult, 1);
      expect(find.byType(HouseholdSheetDialogHost), findsNothing);
    },
  );

  testWidgets('print failure stays open and shows Errors.message copy', (
    tester,
  ) async {
    const error = ApiException(500, 'print');
    await pump(
      tester,
      adminUsernames: const ['ada', 'bob'],
      printPdf: (_, _) async => throw error,
    );

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('household_sheet_print')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();

    expect(find.byType(HouseholdSheetDialogHost), findsOneWidget);
    expect(
      find.text(Errors.message(error, 'print the household sheet')),
      findsOneWidget,
    );
  });

  testWidgets('load failure shows Errors.message copy and Retry recovers', (
    tester,
  ) async {
    var fail = true;
    const error = ApiException(503, 'connect');
    await pump(
      tester,
      adminUsernames: const ['ada'],
      printPdf: (_, _) async {},
      getConnectInfo: () async {
        if (fail) throw error;
        return connectInfo;
      },
    );

    expect(
      find.text(Errors.message(error, 'load your Quark details')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('household_sheet_retry')), findsOneWidget);

    fail = false;
    await tester.tap(find.byKey(const ValueKey('household_sheet_retry')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('household_sheet_details_summary')),
      findsOneWidget,
    );
  });
}
