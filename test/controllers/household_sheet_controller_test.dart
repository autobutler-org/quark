// cspell:ignore EFGH IJKL MNOP
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:quark/controllers/household_sheet_controller.dart';
import 'package:quark/models/hostname_status.dart';
import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State and PDF hand-off behind Print household sheet (#5224).
void main() {
  const connectInfo = QuarkConnectInfo(
    homeAddress: 'https://miller.local',
    fingerprint: 'ABCD-EFGH-IJKL-MNOP',
    pairingLink: 'https://miller.local/connect?id=ABCD-EFGH-IJKL-MNOP',
  );

  const hostname = HostnameStatus(
    available: true,
    hostname: 'miller',
    advertisedHostname: 'miller-home',
  );

  test(
    'loads connect info and hostname, then builds and prints one PDF',
    () async {
      final printed = <(String, Uint8List)>[];
      final controller = HouseholdSheetController(
        adminUsernames: const ['ada', 'bob'],
        getConnectInfo: () async => connectInfo,
        getHostname: () async => hostname,
        activeHostName: () => 'Default',
        loadTheme: () async => pw.ThemeData.base(),
        printPdf: (build, name) async =>
            printed.add((name, await build(PdfPageFormat.letter))),
        clock: () => DateTime(2026, 12, 23),
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.isLoading, isFalse);
      expect(controller.loadError, isNull);
      expect(controller.quarkName, 'miller-home');
      expect(controller.homeAddress, 'https://miller.local');
      expect(controller.quarkId, 'ABCD-EFGH-IJKL-MNOP');
      expect(
        controller.pairingLink,
        'https://miller.local/connect?id=ABCD-EFGH-IJKL-MNOP',
      );
      expect(controller.hasOnlyOneAdmin, isFalse);

      final ok = await controller.printSheet(
        const HouseholdSheetFields(quarkLocation: 'Study shelf'),
      );
      expect(ok, isTrue);
      expect(controller.printError, isNull);
      expect(printed, hasLength(1));
      expect(printed.single.$1, 'Household sheet - miller-home');
      expect(String.fromCharCodes(printed.single.$2.take(4)), '%PDF');
    },
  );

  test(
    'falls back to saved host name or .local host when hostname fails',
    () async {
      final controller = HouseholdSheetController(
        adminUsernames: const ['ada'],
        getConnectInfo: () async => connectInfo,
        getHostname: () async => throw const ApiException(500, 'hostname'),
        activeHostName: () => 'Family Quark',
        loadTheme: () async => pw.ThemeData.base(),
        printPdf: (_, _) async {},
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.loadError, isNull);
      expect(controller.quarkName, 'Family Quark');
      expect(controller.hasOnlyOneAdmin, isTrue);

      final fallbackHost = HouseholdSheetController(
        adminUsernames: const ['ada'],
        getConnectInfo: () async => connectInfo,
        getHostname: () async => throw const ApiException(404, 'hostname'),
        activeHostName: () => 'Default',
        loadTheme: () async => pw.ThemeData.base(),
        printPdf: (_, _) async {},
      );
      addTearDown(fallbackHost.dispose);
      await fallbackHost.load();
      expect(fallbackHost.quarkName, 'miller');
    },
  );

  test('load error blocks printing until retry succeeds', () async {
    var shouldFail = true;
    final controller = HouseholdSheetController(
      adminUsernames: const ['ada'],
      getConnectInfo: () async {
        if (shouldFail) throw const ApiException(503, 'connect');
        return connectInfo;
      },
      getHostname: () async => hostname,
      loadTheme: () async => pw.ThemeData.base(),
      printPdf: (_, _) async {},
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.loadError, isA<ApiException>());
    expect(await controller.printSheet(const HouseholdSheetFields()), isFalse);

    shouldFail = false;
    await controller.load();
    expect(controller.loadError, isNull);
    expect(await controller.printSheet(const HouseholdSheetFields()), isTrue);
  });

  test('print error is captured and returns false', () async {
    const failure = ApiException(500, 'print');
    final controller = HouseholdSheetController(
      adminUsernames: const ['ada'],
      getConnectInfo: () async => connectInfo,
      getHostname: () async => hostname,
      loadTheme: () async => pw.ThemeData.base(),
      printPdf: (_, _) async => throw failure,
    );
    addTearDown(controller.dispose);

    await controller.load();
    final ok = await controller.printSheet(const HouseholdSheetFields());
    expect(ok, isFalse);
    expect(controller.printError, failure);
    expect(controller.isPrinting, isFalse);
  });
}
