import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('renders loading, empty, error, index notice, and cards', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const BackupStatusList(devices: [], isLoading: true),
      size: size,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(tester, const BackupStatusList(devices: []), size: size);
    expect(
      find.byKey(const ValueKey('backup_status_list_empty')),
      findsOneWidget,
    );

    await pumpAt(
      tester,
      const BackupStatusList(
        devices: [
          BackupStatusDeviceItem(
            id: 'phone-a',
            name: "Mom's iPhone",
            headline: 'All 4,212 photos on this phone are safe',
            tone: BackupStatusTone.safe,
            isThisDevice: true,
          ),
        ],
        error: "Couldn't check your photo backup.",
        indexNotice: 'Finishing library check on your Quark.',
      ),
      size: size,
    );
    expect(
      find.byKey(const ValueKey('backup_status_list_error')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('backup_status_list_index_note')),
      findsOneWidget,
    );
    expect(
      find.text('All 4,212 photos on this phone are safe'),
      findsOneWidget,
    );
  });

  testWidgets('forwards device id on pending tap and forget', (tester) async {
    final pendingIds = <String>[];
    final forgottenIds = <String>[];
    await pumpAt(
      tester,
      BackupStatusList(
        devices: const [
          BackupStatusDeviceItem(
            id: 'phone-a',
            name: "Mom's iPhone",
            headline: '38 not yet on your Quark',
            tone: BackupStatusTone.warning,
            pendingLabel: '38 not yet',
          ),
        ],
        onTapPending: pendingIds.add,
        onForget: forgottenIds.add,
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('backup_status_pending_phone-a')),
    );
    await tester.tap(
      find.byKey(const ValueKey('backup_status_forget_phone-a')),
    );
    expect(pendingIds, ['phone-a']);
    expect(forgottenIds, ['phone-a']);
  });
}
