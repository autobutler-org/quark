import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/widgets/feeds/feed_edit_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  testWidgets(
    'FeedEditDialog renders notifyMode options and saves selected mode',
    (tester) async {
      ({String name, String folder, FeedNotifyMode notifyMode})? saved;
      const feed = FeedSubscription(
        id: 10,
        url: 'https://feeds.example/rss.xml',
        title: 'Example Feed',
        name: 'Custom',
        folder: 'Tech',
        notifyMode: FeedNotifyMode.off,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showFeedEditDialog(
                  context,
                  feed: feed,
                  existingFolders: const ['Tech', 'News'],
                  onSave:
                      ({
                        required name,
                        required folder,
                        required notifyMode,
                      }) async {
                        saved = (
                          name: name,
                          folder: folder,
                          notifyMode: notifyMode,
                        );
                      },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('feed_edit_notify_off')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('feed_edit_notify_all')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('feed_edit_notify_digest')),
        findsOneWidget,
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey('feed_edit_notify_digest')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('feed_edit_notify_digest')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
      await tester.pumpAndSettle();

      expect(saved, isNotNull);
      expect(saved!.name, 'Custom');
      expect(saved!.folder, 'Tech');
      expect(saved!.notifyMode, FeedNotifyMode.digest);
    },
  );
}
