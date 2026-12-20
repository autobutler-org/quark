import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/widgets/feeds/feed_edit_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  testWidgets(
    'FeedEditDialog renders notifyMode options and saves selected mode',
    (tester) async {
      ({String name, String folder, FeedNotifyMode? notifyMode})? saved;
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
                        required groupIds,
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

  for (final viewport in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets(
      'FeedEditDialog leaves out notification options when told to at $viewport',
      (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        ({String name, String folder, FeedNotifyMode? notifyMode})? saved;
        const feed = FeedSubscription(
          id: 11,
          url: '',
          title: 'Town Hall',
          folder: 'News',
          published: true,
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
                    existingFolders: const ['News'],
                    showNotifications: false,
                    onSave:
                        ({
                          required name,
                          required folder,
                          required notifyMode,
                          required groupIds,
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

        expect(find.text('Notifications'), findsNothing);
        for (final mode in FeedNotifyMode.values) {
          expect(
            find.byKey(ValueKey('feed_edit_notify_${mode.apiValue}')),
            findsNothing,
          );
        }

        await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
        await tester.pumpAndSettle();
        expect(saved, (name: '', folder: 'News', notifyMode: null));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final viewport in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets(
      'FeedEditDialog regroups a published feed for an admin at $viewport',
      (tester) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        List<int>? savedGroups;
        var saves = 0;
        const feed = FeedSubscription(
          id: 12,
          url: 'https://town.example/rss.xml',
          title: 'Town Hall',
          published: true,
          groups: [FeedPublishedGroup(id: 4, name: 'family')],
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
                    existingFolders: const [],
                    showNotifications: false,
                    publishGroups: const [
                      PrincipalItem(
                        kind: PrincipalKind.group,
                        id: 1,
                        name: 'everyone',
                        isBuiltin: true,
                      ),
                      PrincipalItem(
                        kind: PrincipalKind.group,
                        id: 4,
                        name: 'family',
                      ),
                    ],
                    onSave:
                        ({
                          required name,
                          required folder,
                          required notifyMode,
                          required groupIds,
                        }) async {
                          saves++;
                          savedGroups = groupIds;
                        },
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        // Saving with the groups untouched sends no groups.
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('feed_publish_groups_help')),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('feed_edit_save')),
        );
        await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
        await tester.pumpAndSettle();
        expect(saves, 1);
        expect(savedGroups, isNull);

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('principal_option_group_1')),
        );
        await tester.tap(
          find.byKey(const ValueKey('principal_option_group_1')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('feed_edit_save')),
        );
        await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
        await tester.pumpAndSettle();
        expect(savedGroups, unorderedEquals([1, 4]));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'FeedEditDialog hides notifications once an admin picks a group',
    (tester) async {
      FeedNotifyMode? savedMode = FeedNotifyMode.all;
      List<int>? savedGroups;
      const feed = FeedSubscription(
        id: 13,
        url: 'https://mine.example/rss.xml',
        title: 'Mine',
        notifyMode: FeedNotifyMode.all,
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
                  existingFolders: const [],
                  publishGroups: const [
                    PrincipalItem(
                      kind: PrincipalKind.group,
                      id: 4,
                      name: 'family',
                    ),
                  ],
                  onSave:
                      ({
                        required name,
                        required folder,
                        required notifyMode,
                        required groupIds,
                      }) async {
                        savedMode = notifyMode;
                        savedGroups = groupIds;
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
        find.byKey(const ValueKey('feed_edit_notify_all')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('principal_option_group_4')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feed_edit_notify_all')), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('feed_edit_save')));
      await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
      await tester.pumpAndSettle();
      expect(savedMode, isNull);
      expect(savedGroups, [4]);
    },
  );
}
