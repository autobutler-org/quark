import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_pins_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/chat_pinned_list_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_emoji.dart';

void main() {
  final sentAt = DateTime.utc(2026, 9, 24, 9);
  final pinnedAt = DateTime.utc(2026, 9, 25, 10);

  ChatPinnedMessage entry(
    int id,
    String text, {
    int authorId = 3,
    int pinnedBy = 8,
  }) => ChatPinnedMessage(
    pinnedAt: pinnedAt,
    pinnedBy: pinnedBy,
    pinnedByName: 'carol',
    message: ChatMessage(
      id: id,
      channelId: 7,
      authorId: authorId,
      keyVersion: 1,
      ciphertext: Uint8List.fromList(utf8.encode(text)),
      createdAt: sentAt,
    ),
  );

  testWidgets('renders live pins, jumps on tap, and gates unpin on canPin', (
    tester,
  ) async {
    final emoji = FakeChatEmoji();
    final opened = <String>[];
    final unpinned = <String>[];

    final pins = ChatPinsController(
      fetchPins: (_) async =>
          (pins: [entry(12, 'Wi-Fi password for @bob: cedar-42')], maxPins: 25),
      pinMessage: (_, _) async => throw UnimplementedError(),
      unpinMessage: (_, _) async {},
      ensureKeys: (_) async => true,
      openMessage: (m) => m.ciphertext,
      isUnlocked: () => true,
      keyChanges: ChangeNotifier(),
      events: const Stream.empty(),
    )..setChannel(7, loadNow: false);
    addTearDown(pins.dispose);
    await pins.load();

    Widget buildSheet({required bool canPin}) => MaterialApp(
      theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
      home: Scaffold(
        body: ChatPinnedListSheet(
          pins: pins,
          emoji: emoji.controller,
          authorName: (id) => id == 3 ? 'Ada' : 'Member $id',
          pinnerName: (_, fallback) => fallback,
          shownLine: (line) => line.replaceAll('@bob', '@Bobby'),
          canPin: canPin,
          onOpen: (item) => opened.add(item.messageId),
          onUnpin: unpinned.add,
        ),
      ),
    );

    await tester.pumpWidget(buildSheet(canPin: false));
    expect(find.text('Wi-Fi password for @Bobby: cedar-42'), findsOneWidget);
    expect(find.text('Pinned by carol'), findsOneWidget);
    expect(find.byKey(const ValueKey('pinned_unpin_12')), findsNothing);

    await tester.pumpWidget(buildSheet(canPin: true));
    await tester.tap(find.byKey(const ValueKey('pinned_row_12')));
    await tester.tap(find.byKey(const ValueKey('pinned_unpin_12')));
    expect(opened, ['12']);
    expect(unpinned, ['12']);
  });

  testWidgets('formats load failures through Errors.message', (tester) async {
    final emoji = FakeChatEmoji();
    final pins = ChatPinsController(
      fetchPins: (_) async => throw const ApiException(500, 'pins'),
      pinMessage: (_, _) async => throw UnimplementedError(),
      unpinMessage: (_, _) async {},
      ensureKeys: (_) async => true,
      openMessage: (m) => m.ciphertext,
      isUnlocked: () => true,
      keyChanges: ChangeNotifier(),
      events: const Stream.empty(),
    )..setChannel(7, loadNow: false);
    addTearDown(pins.dispose);
    await pins.load();

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: ChatPinnedListSheet(
            pins: pins,
            emoji: emoji.controller,
            authorName: (id) => '$id',
            pinnerName: (_, fallback) => fallback,
            shownLine: (line) => line,
            onOpen: (_) {},
          ),
        ),
      ),
    );

    expect(
      find.text('Your Quark ran into a problem. Try again.'),
      findsOneWidget,
    );
  });
}
