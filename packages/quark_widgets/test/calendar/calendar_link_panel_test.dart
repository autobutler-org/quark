import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The calendar link panel (#4872): each state it shows, the buttons each
/// state offers and the callbacks they fire, and its layout on a phone.
const _url =
    'https://quark.local/api/v1/calendar/ical?calendarKey=AbCdEfGhIjKlMnOp.'
    'Secret0123456789Secret0123456789Secret01234567';

void main() {
  late List<String> calls;
  setUp(() => calls = []);

  Widget panel({
    bool enabled = false,
    String? url,
    String? lastRead,
    bool changed = false,
    bool isLoading = false,
    String? error,
    bool busy = false,
  }) => SingleChildScrollView(
    child: CalendarLinkPanel(
      enabled: enabled,
      url: url,
      lastRead: lastRead,
      changed: changed,
      isLoading: isLoading,
      error: error,
      busy: busy,
      onGetLink: () => calls.add('get'),
      onMakeNewLink: () => calls.add('new'),
      onTurnOff: () => calls.add('off'),
      onCopy: (text) async => calls.add('copy $text'),
    ),
  );

  testWidgets('with no link it offers to get one', (tester) async {
    await pumpAt(tester, panel());
    expect(find.text('You have no calendar link turned on.'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_link_new')), findsNothing);
    expect(find.byKey(const ValueKey('calendar_link_turn_off')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('calendar_link_get')));
    expect(calls, ['get']);
  });

  testWidgets('a link just made is shown once, with a copy button', (
    tester,
  ) async {
    await pumpAt(
      tester,
      panel(enabled: true, url: _url, lastRead: 'Never used'),
    );
    expect(find.text(_url), findsOneWidget);
    expect(find.text('Never used'), findsOneWidget);
    expect(find.textContaining('shows this link only once'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_link_get')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('calendar_link_copy')));
    await tester.tap(find.byKey(const ValueKey('calendar_link_new')));
    await tester.tap(find.byKey(const ValueKey('calendar_link_turn_off')));
    expect(calls, ['copy $_url', 'new', 'off']);
  });

  testWidgets('a link that is on but not shown says how to get a fresh one', (
    tester,
  ) async {
    await pumpAt(
      tester,
      panel(enabled: true, lastRead: 'Last read 2 hours ago'),
    );
    expect(find.textContaining('Your calendar link is on.'), findsOneWidget);
    expect(find.text('Last read 2 hours ago'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_link_copy')), findsNothing);
  });

  testWidgets('says the link changed when the old one stopped', (tester) async {
    await pumpAt(tester, panel(enabled: true, url: _url, changed: true));
    expect(
      find.text('Your calendar link changed. Copy the new one.'),
      findsOneWidget,
    );
  });

  testWidgets('waits while busy', (tester) async {
    await pumpAt(tester, panel(enabled: true, busy: true));
    await tester.tap(find.byKey(const ValueKey('calendar_link_new')));
    await tester.tap(find.byKey(const ValueKey('calendar_link_turn_off')));
    expect(calls, isEmpty);
  });

  testWidgets('loading and error stand alone', (tester) async {
    await pumpAt(tester, panel(isLoading: true));
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_link_get')), findsNothing);

    await pumpAt(tester, panel(error: "Couldn't load your calendar link."));
    expect(find.text("Couldn't load your calendar link."), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_link_get')), findsNothing);
  });

  testBothViewports('fits a long link and large text without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: panel(
            enabled: true,
            url: _url,
            lastRead: 'Last read 2 hours ago',
            changed: true,
          ),
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('its buttons are labeled, full-size targets', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      panel(enabled: true, lastRead: 'Never used'),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });
}
