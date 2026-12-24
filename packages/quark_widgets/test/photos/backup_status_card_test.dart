import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('renders safe and pending cards without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          spacing: 12,
          children: [
            const BackupStatusCard(
              device: BackupStatusDeviceItem(
                id: 'safe-phone',
                name: "Mom's iPhone",
                headline: 'All 4,212 photos on this phone are safe',
                detail: 'Last backed up 2 hours ago.',
                tone: BackupStatusTone.safe,
                isThisDevice: true,
                facts: ['4,212 photos and videos on this phone are safe'],
              ),
            ),
            BackupStatusCard(
              device: const BackupStatusDeviceItem(
                id: 'pending-phone',
                name: "Dad's Pixel",
                headline: '38 not yet on your Quark',
                detail: '4,212 of 4,250 photos on this phone are safe.',
                tone: BackupStatusTone.warning,
                pendingLabel: '38 not yet',
                facts: ['Checked 3 hours ago'],
                canBackUpNow: true,
              ),
              onTapPending: () {},
              onBackUpNow: () {},
              onForget: () {},
            ),
          ],
        ),
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('backup_status_card_safe-phone')),
      findsOneWidget,
    );
    expect(
      find.text('All 4,212 photos on this phone are safe'),
      findsOneWidget,
    );
    expect(find.text('38 not yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('renders progress tone with QuarkLoader', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Padding(
        padding: EdgeInsets.all(16),
        child: BackupStatusCard(
          device: BackupStatusDeviceItem(
            id: 'syncing',
            name: 'Pixel 9',
            headline: 'Backing up 4,174 of 4,212',
            detail: '38 left',
            tone: BackupStatusTone.progress,
            isThisDevice: true,
          ),
        ),
      ),
      size: size,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Backing up 4,174 of 4,212'), findsOneWidget);
  });

  testWidgets(
    'dispatches every action callback and disables while forgetting',
    (tester) async {
      var tappedPending = 0;
      var tappedBackUp = 0;
      var tappedRetry = 0;
      var tappedAccess = 0;
      var tappedForget = 0;

      await pumpAt(
        tester,
        SingleChildScrollView(
          child: BackupStatusCard(
            device: const BackupStatusDeviceItem(
              id: 'phone-1',
              name: 'My Phone',
              headline: '38 not yet on your Quark',
              tone: BackupStatusTone.error,
              pendingLabel: '38 not yet',
              canBackUpNow: true,
              canRetryAll: true,
              canChangeAccess: true,
            ),
            onTapPending: () => tappedPending++,
            onBackUpNow: () => tappedBackUp++,
            onRetryAll: () => tappedRetry++,
            onChangeAccess: () => tappedAccess++,
            onForget: () => tappedForget++,
          ),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('backup_status_pending_phone-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('backup_status_back_up_phone-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('backup_status_retry_phone-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('backup_status_access_phone-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('backup_status_forget_phone-1')),
      );
      expect(tappedPending, 1);
      expect(tappedBackUp, 1);
      expect(tappedRetry, 1);
      expect(tappedAccess, 1);
      expect(tappedForget, 1);

      await pumpAt(
        tester,
        SingleChildScrollView(
          child: BackupStatusCard(
            device: const BackupStatusDeviceItem(
              id: 'phone-1',
              name: 'My Phone',
              headline: '38 not yet on your Quark',
              tone: BackupStatusTone.warning,
            ),
            onForget: () => tappedForget++,
            isForgetting: true,
          ),
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('backup_status_forget_phone-1')),
      );
      expect(tappedForget, 1);
    },
  );
}
