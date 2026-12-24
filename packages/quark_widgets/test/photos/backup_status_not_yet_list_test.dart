import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports(
    'renders not-yet items with plain reasons and empty state',
    (tester, size) async {
      await pumpAt(tester, const BackupStatusNotYetList(items: []), size: size);
      expect(
        find.byKey(const ValueKey('backup_status_not_yet_empty')),
        findsOneWidget,
      );

      await pumpAt(
        tester,
        BackupStatusNotYetList(
          items: const [
            BackupStatusNotYetItem(
              id: 'a1',
              title: 'IMG_4812.HEIC',
              reason: 'Waiting for Wi-Fi',
              libraryName: 'Personal library',
            ),
            BackupStatusNotYetItem(
              id: 'a2',
              title: 'IMG_4815.JPG',
              reason: 'File changed since upload',
              libraryName: 'Summer trip',
            ),
            BackupStatusNotYetItem(
              id: 'a3',
              title: 'IMG_4819.HEIC',
              reason: 'Backing up now',
              isRetrying: true,
            ),
          ],
          onRetryItem: (_) {},
          onRetryAll: () {},
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('backup_status_not_yet_list')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('backup_status_not_yet_item_a1')),
        findsOneWidget,
      );
      expect(find.text('Waiting for Wi-Fi · Personal library'), findsOneWidget);
      expect(
        find.text('File changed since upload · Summer trip'),
        findsOneWidget,
      );
      expect(find.byType(QuarkLoader), findsOneWidget);
    },
  );

  testWidgets('forwards per-item retry and retry-all callbacks', (
    tester,
  ) async {
    final retried = <String>[];
    var retriedAll = 0;

    await pumpAt(
      tester,
      BackupStatusNotYetList(
        items: const [
          BackupStatusNotYetItem(
            id: 'a1',
            title: 'IMG_4812.HEIC',
            reason: 'Waiting for Wi-Fi',
          ),
          BackupStatusNotYetItem(
            id: 'a2',
            title: 'IMG_4815.JPG',
            reason: 'File changed since upload',
          ),
        ],
        onRetryItem: retried.add,
        onRetryAll: () => retriedAll++,
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('backup_status_not_yet_retry_a2')),
    );
    await tester.tap(
      find.byKey(const ValueKey('backup_status_not_yet_retry_all')),
    );

    expect(retried, ['a2']);
    expect(retriedAll, 1);
  });
}
