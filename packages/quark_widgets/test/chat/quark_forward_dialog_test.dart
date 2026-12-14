import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Picking where to forward a message (#4638): the places listed, one tap
/// each, the ones that can't take a copy now disabled with why, and
/// everything held while a copy goes.
void main() {
  const general = ChatChannelItem(id: '1', name: 'general');
  const family = ChatChannelItem(id: '2', name: 'family', isPrivate: true);
  const bob = ChatChannelItem(id: '4', name: 'bob', isDirect: true);

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<List<String>> pumpDialog(
    WidgetTester tester, {
    Size size = wideViewport,
    List<ChatChannelItem> destinations = const [general, family, bob],
    Map<String, String> unavailable = const {},
    String? sendingId,
    String? error,
  }) async {
    final log = <String>[];
    await pumpAt(
      tester,
      QuarkForwardDialog(
        destinations: destinations,
        unavailable: unavailable,
        sendingId: sendingId,
        error: error,
        onSelected: (item) => log.add('select ${item.id}'),
        onCancel: () => log.add('cancel'),
      ),
      size: size,
    );
    return log;
  }

  testBothViewports('lists channels and direct messages, one tap each', (
    tester,
    size,
  ) async {
    final log = await pumpDialog(tester, size: size);

    expect(find.text('Forward to'), findsOneWidget);
    expect(find.text('#general'), findsOneWidget);
    expect(find.text('#family'), findsOneWidget);
    expect(find.text('bob'), findsOneWidget);
    expect(find.textContaining('does not say who wrote it'), findsOneWidget);

    await tester.tap(key('forward_destination_4'));
    await tester.tap(key('forward_cancel'));

    expect(log, ['select 4', 'cancel']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a place that cannot take a copy now says why', (
    tester,
    size,
  ) async {
    final log = await pumpDialog(
      tester,
      size: size,
      unavailable: const {'1': 'Slow mode: you can post again at 10:05.'},
    );

    expect(find.text('Slow mode: you can post again at 10:05.'), findsOne);
    await tester.tap(key('forward_destination_1'));

    expect(log, isEmpty);
  });

  testBothViewports('holds every row while a copy goes', (tester, size) async {
    final log = await pumpDialog(
      tester,
      size: size,
      sendingId: '2',
      error: "Couldn't forward the message.",
    );

    expect(
      find.descendant(
        of: key('forward_destination_2'),
        matching: find.byType(QuarkLoader),
      ),
      findsOneWidget,
    );
    expect(find.text("Couldn't forward the message."), findsOneWidget);
    await tester.tap(key('forward_destination_1'));
    await tester.tap(key('forward_cancel'));

    expect(log, isEmpty);
  });

  testWidgets('says so when there is nowhere to forward to', (tester) async {
    await pumpDialog(tester, destinations: const []);

    expect(key('forward_empty'), findsOneWidget);
  });
}
