// cspell:ignore EFGH IJKL MNOP
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Dialog for preparing the printable household sheet (#5224).
void main() {
  HouseholdSheetDialog dialog({
    bool hasOnlyOneAdmin = false,
    bool isLoading = false,
    String? loadError,
    bool isPrinting = false,
    String? error,
    VoidCallback? onRetry,
    VoidCallback? onNameSecondAdult,
    ValueChanged<HouseholdSheetFields>? onPrint,
    VoidCallback? onCancel,
  }) => HouseholdSheetDialog(
    quarkName: 'Miller Quark',
    homeAddress: 'https://miller.local',
    quarkId: 'ABCD-EFGH-IJKL-MNOP',
    adminUsernames: hasOnlyOneAdmin ? const ['ada'] : const ['ada', 'bob'],
    hasOnlyOneAdmin: hasOnlyOneAdmin,
    isLoading: isLoading,
    loadError: loadError,
    isPrinting: isPrinting,
    error: error,
    onRetry: onRetry,
    onNameSecondAdult: onNameSecondAdult,
    onPrint: onPrint ?? (_) {},
    onCancel: onCancel ?? () {},
  );

  testBothViewports(
    'shows Quark summary, optional fields, and separate-paper note, then prints',
    (tester, size) async {
      HouseholdSheetFields? printed;
      var canceled = 0;

      await pumpAt(
        tester,
        dialog(
          onPrint: (fields) => printed = fields,
          onCancel: () => canceled++,
        ),
        size: size,
      );

      expect(find.text('Print household sheet'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('household_sheet_details_summary')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('household_sheet_one_admin_notice')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('household_sheet_secrets_notice')),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Write your recovery phrase by hand on separate paper',
        ),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('household_sheet_quark_location')),
        'Study shelf',
      );
      await tester.enterText(
        find.byKey(const ValueKey('household_sheet_backup_drives')),
        'Hall closet',
      );
      await tester.enterText(
        find.byKey(const ValueKey('household_sheet_backup_key')),
        'Desk drawer envelope',
      );
      await tester.enterText(
        find.byKey(const ValueKey('household_sheet_recovery_phrase')),
        'Home safe',
      );
      await tester.enterText(
        find.byKey(const ValueKey('household_sheet_internet_contract')),
        'Ada',
      );
      await tester.enterText(
        find.byKey(const ValueKey('household_sheet_internet_box')),
        'Ada',
      );
      await tester.enterText(
        find.byKey(const ValueKey('household_sheet_custom_domain')),
        'Bob',
      );
      await tester.enterText(
        find.byKey(const ValueKey('household_sheet_connection_service')),
        'https://connect.example.org',
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('household_sheet_print')));
      await tester.pump();
      expect(
        printed,
        const HouseholdSheetFields(
          quarkLocation: 'Study shelf',
          backupDrivesLocation: 'Hall closet',
          backupKeyLocation: 'Desk drawer envelope',
          recoveryPhraseLocation: 'Home safe',
          internetContractHolder: 'Ada',
          internetBoxLoginHolder: 'Ada',
          customDomainHolder: 'Bob',
          connectionService: 'https://connect.example.org',
        ),
      );

      await tester.tap(find.byKey(const ValueKey('household_sheet_cancel')));
      await tester.pump();
      expect(canceled, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'with one admin shows notice and links to naming a second adult',
    (tester, size) async {
      var linked = 0;
      await pumpAt(
        tester,
        dialog(hasOnlyOneAdmin: true, onNameSecondAdult: () => linked++),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('household_sheet_one_admin_notice')),
        findsOneWidget,
      );
      final link = find.byKey(
        const ValueKey('household_sheet_name_second_adult'),
      );
      await tester.ensureVisible(link);
      await tester.pumpAndSettle();
      await tester.tap(link);
      await tester.pump();
      expect(linked, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('loading disables Print and shows a loader', (tester) async {
    var printed = 0;
    await pumpAt(
      tester,
      dialog(isLoading: true, onPrint: (_) => printed++),
      size: wideViewport,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('household_sheet_print')));
    await tester.pump();
    expect(printed, 0);
  });

  testWidgets('load error disables Print and offers Retry', (tester) async {
    var retried = 0;
    var printed = 0;
    await pumpAt(
      tester,
      dialog(
        loadError: "Couldn't load your Quark details.",
        onRetry: () => retried++,
        onPrint: (_) => printed++,
      ),
      size: wideViewport,
    );

    expect(find.text("Couldn't load your Quark details."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('household_sheet_retry')));
    await tester.tap(find.byKey(const ValueKey('household_sheet_print')));
    await tester.pump();
    expect(retried, 1);
    expect(printed, 0);
  });

  testWidgets('while printing disables actions and displays print error', (
    tester,
  ) async {
    var printed = 0;
    var canceled = 0;
    var linked = 0;
    await pumpAt(
      tester,
      dialog(
        hasOnlyOneAdmin: true,
        isPrinting: true,
        error: "Couldn't print the household sheet.",
        onNameSecondAdult: () => linked++,
        onPrint: (_) => printed++,
        onCancel: () => canceled++,
      ),
      size: wideViewport,
    );

    expect(find.text("Couldn't print the household sheet."), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('household_sheet_print')));
    await tester.tap(find.byKey(const ValueKey('household_sheet_cancel')));
    await tester.tap(
      find.byKey(const ValueKey('household_sheet_name_second_adult')),
    );
    await tester.pump();
    expect(printed, 0);
    expect(canceled, 0);
    expect(linked, 0);
  });
}
