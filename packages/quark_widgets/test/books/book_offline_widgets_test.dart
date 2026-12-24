import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  group('BookOfflineBadge', () {
    testBothViewports('renders saved badge with size without overflow', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        const Padding(
          padding: EdgeInsets.all(16),
          child: BookOfflineBadge(
            state: BookOfflineItemState(
              status: BookOfflineStatus.saved,
              bytes: 14800000,
            ),
            showSize: true,
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('book_offline_badge')), findsOneWidget);
      expect(find.textContaining('Saved on this phone'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testBothViewports(
      'renders determinate download progress and failed state',
      (tester, size) async {
        await pumpAt(
          tester,
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BookOfflineBadge(
                state: BookOfflineItemState(
                  status: BookOfflineStatus.downloading,
                  progress: 0.45,
                ),
                keyPrefix: 'dl',
              ),
              SizedBox(height: 8),
              BookOfflineBadge(
                state: BookOfflineItemState(status: BookOfflineStatus.failed),
                keyPrefix: 'fail',
              ),
              BookOfflineBadge(state: BookOfflineItemState.notSaved),
            ],
          ),
          size: size,
        );

        expect(find.byKey(const ValueKey('dl_badge_progress')), findsOneWidget);
        expect(find.text('Saving · 45%'), findsOneWidget);
        expect(find.text('Save failed'), findsOneWidget);
        expect(find.byKey(const ValueKey('book_offline_badge')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('invokes onTap callback when tapped', (tester) async {
      var tapped = false;
      await pumpAt(
        tester,
        BookOfflineBadge(
          state: const BookOfflineItemState(status: BookOfflineStatus.saved),
          onTap: () => tapped = true,
        ),
      );

      await tester.tap(find.byKey(const ValueKey('book_offline_badge')));
      expect(tapped, isTrue);
    });
  });

  group('BookOfflineBanner', () {
    testBothViewports('renders offline headline, detail, and retry target', (
      tester,
      size,
    ) async {
      var retried = false;
      await pumpAt(
        tester,
        BookOfflineBanner(
          headline: 'Offline — showing books saved on this phone',
          detail: '2 reading positions will sync when you reconnect.',
          onRetry: () => retried = true,
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('book_offline_banner')), findsOneWidget);
      expect(
        find.text('Offline — showing books saved on this phone'),
        findsOneWidget,
      );
      expect(
        find.text('2 reading positions will sync when you reconnect.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('book_offline_banner_retry')));
      expect(retried, isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('BookOfflineStorageBar', () {
    testBothViewports(
      'shows plain-words storage summary, progress, and remove all',
      (tester, size) async {
        var removedAll = false;
        await pumpAt(
          tester,
          BookOfflineStorageBar(
            bookCount: 2,
            usedBytes: 15 * 1024 * 1024,
            limitBytes: 2 * 1024 * 1024 * 1024,
            summary: '2 books · 15 MB of 2 GB used on this phone',
            onRemoveAll: () => removedAll = true,
          ),
          size: size,
        );

        expect(
          find.byKey(const ValueKey('book_offline_storage_bar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book_offline_storage_progress')),
          findsOneWidget,
        );
        expect(
          find.text('2 books · 15 MB of 2 GB used on this phone'),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('book_offline_storage_remove_all')),
        );
        expect(removedAll, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('hides Remove all and progress bar when zero books are saved', (
      tester,
    ) async {
      await pumpAt(
        tester,
        BookOfflineStorageBar(
          bookCount: 0,
          usedBytes: 0,
          limitBytes: 2 * 1024 * 1024 * 1024,
          onRemoveAll: () {},
        ),
      );

      expect(
        find.byKey(const ValueKey('book_offline_storage_remove_all')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('book_offline_storage_progress')),
        findsNothing,
      );
    });
  });
}
