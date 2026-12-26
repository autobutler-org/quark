import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Household chat system notice settings form (#3566, #5551): master toggle,
/// target channel dropdown (`general` default), four category toggles
/// (`Backups`, `Updates`, `Sharing`, `Calendar`), save/cancel callbacks,
/// loading/saving/error states, and 48dp tap targets across narrow and wide
/// viewports.
void main() {
  const sampleChannels = [
    ChatNoticeChannelOption(id: '1', name: 'general', isDefault: true),
    ChatNoticeChannelOption(id: '2', name: 'ops'),
  ];

  Finder key(String value) => find.byKey(ValueKey(value));

  testBothViewports(
    'toggles master switch, picks target channel, toggles categories, and saves',
    (tester, size) async {
      var enabled = false;
      String? channelId = '1';
      var categories = const ChatNoticeCategoriesData();
      var saved = 0;
      var canceled = 0;

      await pumpAt(
        tester,
        StatefulBuilder(
          builder: (context, setState) => QuarkChatNoticeSettingsForm(
            enabled: enabled,
            selectedChannelId: channelId,
            channels: sampleChannels,
            categories: categories,
            onEnabledChanged: (next) => setState(() => enabled = next),
            onChannelChanged: (next) => setState(() => channelId = next),
            onCategoriesChanged: (next) => setState(() => categories = next),
            onCancel: () => canceled++,
            onSave: () => saved++,
          ),
        ),
        size: size,
      );

      expect(
        find.text(QuarkChatNoticeSettingsForm.masterToggleLabel),
        findsOneWidget,
      );
      expect(find.text('# general (default)'), findsOneWidget);
      await expectTapTargetGuidelines(tester);

      await tester.tap(key('chat_notice_settings_enabled'));
      await tester.pump();
      expect(enabled, isTrue);

      await tester.ensureVisible(key('chat_notice_settings_channel'));
      await tester.tap(key('chat_notice_settings_channel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('# ops').last);
      await tester.pumpAndSettle();
      expect(channelId, '2');

      await tester.ensureVisible(key('chat_notice_settings_category_sharing'));
      await tester.tap(key('chat_notice_settings_category_sharing'));
      await tester.pump();
      expect(categories.sharing, isFalse);
      expect(categories.backup, isTrue);

      await tester.ensureVisible(key('chat_notice_settings_save'));
      await tester.tap(key('chat_notice_settings_save'));
      await tester.tap(key('chat_notice_settings_cancel'));
      expect(saved, 1);
      expect(canceled, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('shows loader while loading and surfaces error sentence', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkChatNoticeSettingsForm(
        enabled: false,
        selectedChannelId: '1',
        channels: sampleChannels,
        categories: ChatNoticeCategoriesData(),
        isLoading: true,
      ),
      size: wideViewport,
    );
    expect(key('chat_notice_settings_loading'), findsOneWidget);

    await pumpAt(
      tester,
      const QuarkChatNoticeSettingsForm(
        enabled: true,
        selectedChannelId: '1',
        channels: sampleChannels,
        categories: ChatNoticeCategoriesData(),
        error: "Couldn't save notice settings.",
      ),
      size: wideViewport,
    );
    expect(key('chat_notice_settings_error'), findsOneWidget);
    expect(find.text("Couldn't save notice settings."), findsOneWidget);
  });
}
