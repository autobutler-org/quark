import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  group('BackupStatusList', () {
    testBothViewports(
      'renders loading, empty, error, index notice, and cards',
      (tester, size) async {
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
      },
    );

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

    testBothViewports(
      'renders checking progress message instead of spinner, libraries, and not-yet items',
      (tester, size) async {
        final selectedLibraries = <String>[];
        final retriedItems = <String>[];
        var retriedAll = 0;

        await pumpAt(
          tester,
          BackupStatusList(
            devices: const [],
            isLoading: true,
            progressMessage: 'Checking 12,000 of 100,000 photos…',
            progressValue: 0.12,
            libraries: const [
              BackupStatusLibraryItem(
                id: 'personal',
                name: 'Personal library',
                kindLabel: 'Personal library',
                headline: 'All 1,000 photos are safe',
                tone: BackupStatusTone.safe,
              ),
              BackupStatusLibraryItem(
                id: 'album:1',
                name: 'Family trip',
                kindLabel: 'Shared album',
                headline: '2 not yet on your Quark',
                tone: BackupStatusTone.warning,
                pendingLabel: '2 not yet',
              ),
            ],
            notYetItems: const [
              BackupStatusNotYetItem(
                id: 'item-1',
                title: 'IMG_01.HEIC',
                reason: 'Waiting for Wi-Fi',
                libraryName: 'Family trip',
              ),
            ],
            onSelectLibrary: selectedLibraries.add,
            onRetryItem: retriedItems.add,
            onRetryNotYetAll: () => retriedAll++,
          ),
          size: size,
        );

        expect(
          find.byKey(const ValueKey('backup_status_list_progress')),
          findsOneWidget,
        );
        expect(find.text('Checking 12,000 of 100,000 photos…'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.byType(QuarkLoader), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('backup_status_library_card_album:1')),
        );
        await tester.tap(
          find.byKey(const ValueKey('backup_status_not_yet_retry_item-1')),
        );
        await tester.tap(
          find.byKey(const ValueKey('backup_status_not_yet_retry_all')),
        );

        expect(selectedLibraries, ['album:1']);
        expect(retriedItems, ['item-1']);
        expect(retriedAll, 1);
      },
    );
  });

  group('BackupStatusNotYetList', () {
    testBothViewports(
      'renders not-yet items with plain reasons and empty state',
      (tester, size) async {
        await pumpAt(
          tester,
          const BackupStatusNotYetList(items: []),
          size: size,
        );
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
        expect(
          find.text('Waiting for Wi-Fi · Personal library'),
          findsOneWidget,
        );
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
  });
}
