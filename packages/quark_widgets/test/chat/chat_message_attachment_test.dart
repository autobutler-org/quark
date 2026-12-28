import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Photos and videos in the thread (#5836), through `QuarkMessageList`.
void main() {
  const photo = ChatAttachmentItem(
    id: 'photo',
    name: 'beach.jpg',
    mime: 'image/jpeg',
    size: 2048,
    kind: ChatAttachmentKind.image,
    width: 3000,
    height: 4000,
  );
  const clip = ChatAttachmentItem(
    id: 'clip',
    name: 'walk.mp4',
    mime: 'video/mp4',
    size: 4096,
    kind: ChatAttachmentKind.video,
    width: 400,
    height: 225,
  );
  const note = ChatAttachmentItem(
    id: 'note',
    name: 'directions.pdf',
    mime: 'application/pdf',
    size: 1536,
    kind: ChatAttachmentKind.file,
  );

  ChatAttachmentItem sized(int? width, int? height) => ChatAttachmentItem(
    id: 'photo',
    name: 'beach.jpg',
    mime: 'image/jpeg',
    size: 2048,
    kind: ChatAttachmentKind.image,
    width: width,
    height: height,
  );

  const desktop = TargetPlatformVariant({TargetPlatform.macOS});
  const phone = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.android,
  });

  Finder key(String value) => find.byKey(ValueKey(value));

  Future<List<String>> pumpMessage(
    WidgetTester tester,
    List<ChatAttachmentItem> attachments, {
    Size size = wideViewport,
    String body = '',
    bool draws = true,
    bool saves = true,
  }) async {
    final events = <String>[];
    String ids(List<ChatAttachmentItem> items) =>
        items.map((i) => i.id).join(',');
    await pumpAt(
      tester,
      QuarkMessageList(
        messages: [
          ChatMessageItem(
            id: 'm',
            authorId: 'ada',
            authorName: 'Ada',
            sentAt: DateTime(2026, 1, 2, 3, 4),
            body: body,
            attachments: attachments,
          ),
        ],
        onOpenAttachment: (id, item) => events.add('open $id ${item.id}'),
        onPlayAttachment: (id, item) => events.add('play $id ${item.id}'),
        onSaveAttachmentsToDevice: saves
            ? (id, items) => events.add('device $id ${ids(items)}')
            : null,
        onSaveAttachmentsToFiles: saves
            ? (id, items) => events.add('files $id ${ids(items)}')
            : null,
        thumbnailBuilder: (context, item) =>
            draws ? SizedBox.expand(key: ValueKey('drawn_${item.id}')) : null,
      ),
      size: size,
    );
    return events;
  }

  /// Holds a mouse button down on [target] and lets go.
  Future<void> holdMouse(WidgetTester tester, Finder target) async {
    final gesture = await tester.startGesture(
      tester.getCenter(target),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testBothViewports('a photo and a video are the picture alone', (
    tester,
    size,
  ) async {
    await pumpMessage(tester, const [photo, clip], size: size);

    expect(tester.takeException(), isNull);
    expect(find.byType(ChatAttachmentTile), findsNothing);
    expect(find.text('beach.jpg'), findsNothing);
    expect(find.text('walk.mp4'), findsNothing);
    expect(find.text('2 KiB'), findsNothing);
    expect(find.text('Save to device'), findsNothing);
    expect(key('chat_attachment_play_clip'), findsOneWidget);
    expect(key('chat_attachment_play_photo'), findsNothing);

    final drawn = tester.getSize(key('drawn_photo'));
    expect(drawn.aspectRatio, closeTo(3 / 4, 0.01));
    expect(drawn.width, lessThanOrEqualTo(size.width));
    expect(
      tester.getSize(key('drawn_clip')).aspectRatio,
      closeTo(400 / 225, 0.01),
    );
  });

  for (final (name, item, expected) in [
    ('a tall photo stops at 480', sized(3000, 4000), const Size(360, 480)),
    ('a wide photo stops at 400', sized(4000, 3000), const Size(400, 300)),
    ('a small photo is not scaled up', sized(120, 90), const Size(120, 90)),
    ('a long screenshot is cropped', sized(1000, 9000), const Size(160, 480)),
    ('a panorama is cropped', sized(9000, 1000), const Size(400, 400 / 3)),
    ('an unknown size holds a box', sized(null, null), const Size(280, 160)),
  ]) {
    testWidgets(name, (tester) async {
      await pumpMessage(tester, [item]);
      final drawn = tester.getSize(key('drawn_photo'));
      expect(drawn.width, closeTo(expected.width, 0.01));
      expect(drawn.height, closeTo(expected.height, 0.01));
    });
  }

  testWidgets('a tap opens a photo and plays a video', (tester) async {
    final events = await pumpMessage(tester, const [photo, clip]);

    await tester.tap(key('chat_attachment_photo'));
    await tester.tap(key('chat_attachment_play_clip'));
    await tester.tapAt(
      tester.getTopLeft(key('chat_attachment_clip')) + const Offset(8, 8),
    );

    expect(events, ['open m photo', 'play m clip', 'play m clip']);
  });

  testBothViewports('a file and a photo with no picture keep their card', (
    tester,
    size,
  ) async {
    final events = await pumpMessage(
      tester,
      const [photo, note],
      size: size,
      draws: false,
    );

    expect(tester.takeException(), isNull);
    expect(find.byType(ChatAttachmentTile), findsNWidgets(2));
    expect(find.text('beach.jpg'), findsOneWidget);
    await tester.tap(key('chat_attachment_save_device_photo'));
    await tester.tap(key('chat_attachment_save_files_note'));
    expect(events, ['device m photo', 'files m note']);
  });

  for (final item in const [photo, clip]) {
    testWidgets('a long press on ${item.name} saves it on a phone', (
      tester,
    ) async {
      final events = await pumpMessage(tester, [item], size: narrowViewport);
      expect(key('message_menu_m'), findsNothing);

      for (final where in ['device', 'files']) {
        await tester.longPress(key('chat_attachment_${item.id}'));
        await tester.pumpAndSettle();
        await tester.tap(key('message_save_${where}_m'));
        await tester.pumpAndSettle();
      }

      expect(events, ['device m ${item.id}', 'files m ${item.id}']);
      expect(tester.takeException(), isNull);
    }, variant: phone);

    testWidgets('a held mouse button on ${item.name} saves it', (tester) async {
      final events = await pumpMessage(tester, [item]);

      for (final where in ['device', 'files']) {
        await holdMouse(tester, key('chat_attachment_${item.id}'));
        await tester.tap(key('message_save_${where}_m'));
        await tester.pumpAndSettle();
      }

      expect(events, ['device m ${item.id}', 'files m ${item.id}']);
    }, variant: desktop);

    testWidgets('the three-dot menu saves ${item.name}', (tester) async {
      final events = await pumpMessage(tester, [item]);

      for (final where in ['device', 'files']) {
        await tester.tap(key('message_menu_m'));
        await tester.pumpAndSettle();
        await tester.tap(key('message_save_${where}_m'));
        await tester.pumpAndSettle();
      }

      expect(events, ['device m ${item.id}', 'files m ${item.id}']);
    }, variant: desktop);
  }

  testWidgets('of several, a hold saves one and the menu saves all', (
    tester,
  ) async {
    final events = await pumpMessage(tester, const [clip, photo]);

    await holdMouse(tester, key('chat_attachment_clip'));
    await tester.tap(key('message_save_device_m'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_menu_m'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_save_device_m'));
    await tester.pumpAndSettle();
    await tester.tap(
      key('chat_attachment_photo'),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.tap(key('message_save_files_m'));
    await tester.pumpAndSettle();

    expect(events, [
      'device m clip',
      'device m clip,photo',
      'files m clip,photo',
    ]);
  }, variant: desktop);

  testWidgets('no save action, and a file alone, leave the menu out', (
    tester,
  ) async {
    await pumpMessage(tester, const [photo], saves: false);
    expect(key('message_menu_m'), findsNothing);

    await pumpMessage(tester, const [note]);
    expect(key('message_menu_m'), findsNothing);
  }, variant: desktop);

  testWidgets('text beside a photo is still selected with the mouse', (
    tester,
  ) async {
    await pumpMessage(tester, const [photo], body: 'the beach at noon');
    final body = tester.getRect(key('message_body_m'));
    final gesture = await tester.startGesture(
      body.centerLeft + const Offset(2, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(body.centerLeft + const Offset(90, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: key('message_body_m'),
        matching: find.byType(RichText),
      ),
    );
    expect(paragraph.selections.single.isCollapsed, isFalse);
    expect(find.byType(PopupMenuItem<int>), findsNothing);

    // Holding the button on the text is still not the menu's.
    await holdMouse(tester, key('message_body_m'));
    expect(find.byType(PopupMenuItem<int>), findsNothing);
  }, variant: desktop);

  testWidgets('a screen reader hears the name and finds both saves', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final events = await pumpMessage(tester, const [photo, clip]);

    for (final (item, label) in [
      (photo, 'Photo, beach.jpg'),
      (clip, 'Video, walk.mp4'),
    ]) {
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      for (final action in ['Save to device', 'Save to my files']) {
        node.owner!.performAction(
          node.id,
          SemanticsAction.customAction,
          CustomSemanticsAction.getIdentifier(
            CustomSemanticsAction(label: action),
          ),
        );
      }
      expect(events, ['device m ${item.id}', 'files m ${item.id}']);
      events.clear();
    }
    semantics.dispose();
  });

  group('a voice message (#5837)', () {
    const voice = ChatAttachmentItem(
      id: 'voice',
      name: 'Voice message 2026-12-28 10-00-00.m4a',
      mime: 'audio/mp4',
      size: 4096,
      kind: ChatAttachmentKind.voice,
      voice: ChatVoiceItem(duration: Duration(seconds: 12)),
    );

    testWidgets('is a card with its length where nothing plays it', (
      tester,
    ) async {
      await pumpMessage(tester, [voice]);
      expect(find.text('Voice message'), findsOneWidget);
      expect(find.text('0:12'), findsOneWidget);
      expect(find.textContaining('.m4a'), findsNothing);
      expect(find.text('Save to device'), findsNothing);
    });

    testWidgets('saves from the message menu', (tester) async {
      final events = await pumpMessage(tester, [voice]);
      await tester.tap(key('message_menu_m'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_save_device_m'));
      await tester.pumpAndSettle();
      expect(events, ['device m voice']);
    }, variant: desktop);

    testWidgets('is what the caller builds, with no card', (tester) async {
      await pumpAt(
        tester,
        QuarkMessageList(
          messages: [
            ChatMessageItem(
              id: 'm',
              authorId: 'ada',
              authorName: 'Ada',
              sentAt: DateTime(2026),
              body: '',
              attachments: const [voice],
            ),
          ],
          voiceBuilder: (_, item) => Text('player of ${item.id}'),
        ),
      );
      expect(find.text('player of voice'), findsOneWidget);
      expect(key('chat_attachment_voice'), findsNothing);
    });
  });

  testWidgets('only a voice message offers to save from there on', (
    tester,
  ) async {
    final events = <String>[];
    ChatMessageItem message(String id, ChatAttachmentKind kind) =>
        ChatMessageItem(
          id: id,
          authorId: 'ada',
          authorName: 'Ada',
          sentAt: DateTime(2026, 1, 2, 3, 4),
          body: '',
          attachments: [
            ChatAttachmentItem(
              id: 'a$id',
              name: 'a',
              mime: 'audio/mp4',
              size: 1,
              kind: kind,
              voice: kind == ChatAttachmentKind.voice
                  ? const ChatVoiceItem(duration: Duration(seconds: 5))
                  : null,
            ),
          ],
        );
    await pumpAt(
      tester,
      QuarkMessageList(
        messages: [
          message('file', ChatAttachmentKind.file),
          message('voice', ChatAttachmentKind.voice),
        ],
        onReply: (_) {},
        onSaveVoicesFrom: events.add,
      ),
    );
    await tester.tap(key('message_menu_file'));
    await tester.pumpAndSettle();
    expect(find.text('Save voice messages from here…'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await tester.tap(key('message_menu_voice'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_save_voices_voice'));
    await tester.pumpAndSettle();
    expect(events, ['voice']);
  }, variant: desktop);
}
