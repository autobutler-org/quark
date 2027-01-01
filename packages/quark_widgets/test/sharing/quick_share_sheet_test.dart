import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// What Share opens on a file (#5873): faces that share in one tap, a button
/// that sends the file, and the full controls folded away.
void main() {
  const maya = PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'maya');
  const leo = PrincipalItem(kind: PrincipalKind.user, id: 3, name: 'leo');
  const everyone = PrincipalItem(
    kind: PrincipalKind.group,
    id: 1,
    name: 'everyone',
    isBuiltin: true,
  );

  Finder key(String value) => find.byKey(ValueKey(value));

  testBothViewports('shares on one tap, and opens access for who has it', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpInSheet(
      tester,
      QuickShareSheet(
        people: [
          maya,
          leo,
          for (var i = 10; i < 30; i++)
            PrincipalItem(
              kind: PrincipalKind.user,
              id: i,
              name: 'someone with a long name $i',
            ),
          everyone,
        ],
        sharedKeys: const {'user_3'},
        onShare: (person) => events.add('share ${person.name}'),
        onManage: () => events.add('manage'),
        onSend: (_) {},
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(key('quick_share_user_2'));
    await tester.tap(key('quick_share_user_3'));
    expect(events, ['share maya', 'manage']);
    expect(find.bySemanticsLabel('Share with maya'), findsOneWidget);
    expect(find.bySemanticsLabel('leo, has access'), findsOneWidget);
  });

  testWidgets('says who can view it now, with Undo', (tester) async {
    var undone = 0;
    Widget sheet(PrincipalItem person, {Set<String> busy = const {}}) =>
        QuickShareSheet(
          people: const [maya, everyone],
          busyKeys: busy,
          justShared: person,
          onShare: (_) {},
          onUndo: () => undone++,
        );
    await pumpInSheet(tester, sheet(maya));
    expect(find.text('maya can view this'), findsOneWidget);
    await tester.tap(key('share_undo'));
    expect(undone, 1);

    await pumpInSheet(tester, sheet(everyone));
    expect(find.text('Everyone on this Quark can view this'), findsOneWidget);

    await pumpInSheet(tester, sheet(maya, busy: {'user_2'}));
    await tester.tap(key('share_undo'));
    expect(undone, 1, reason: 'the undo is already on its way');
  });

  testBothViewports('sends, reporting where the button is', (
    tester,
    size,
  ) async {
    final origins = <Rect>[];
    await pumpInSheet(
      tester,
      QuickShareSheet(
        onSend: origins.add,
        sendNote: 'May include a place',
        sendFormat: const Text('As PDF'),
      ),
      size: size,
    );
    await tester.tap(key('share_send_copy'));
    expect(origins, [tester.getRect(key('share_send_copy'))]);
    expect(find.text('May include a place'), findsOneWidget);
    expect(key('share_manage'), findsNothing);
  });

  testWidgets('ignores taps while sending', (tester) async {
    final origins = <Rect>[];
    await pumpInSheet(
      tester,
      QuickShareSheet(onSend: origins.add, isSending: true),
    );
    await tester.tap(key('share_send_copy'));
    expect(origins, isEmpty);
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  testWidgets('the button can say it does something else', (tester) async {
    await pumpInSheet(
      tester,
      QuickShareSheet(onSend: (_) {}, sendLabel: 'Save a copy to send'),
    );
    expect(find.text('Save a copy to send'), findsOneWidget);
    expect(find.text('Send with another app'), findsNothing);
  });

  testWidgets('says how far along it is, with a way out', (tester) async {
    var canceled = 0;
    await pumpInSheet(
      tester,
      QuickShareSheet(
        onSend: (_) {},
        isSending: true,
        sendProgress: 0.429,
        onCancelSend: () => canceled++,
      ),
    );
    expect(find.text('Getting it ready… 42%'), findsOneWidget);
    await tester.tap(key('share_send_cancel'));
    expect(canceled, 1);
  });

  testWidgets('can send while the people load', (tester) async {
    await pumpInSheet(tester, QuickShareSheet(isLoading: true, onSend: (_) {}));
    expect(key('share_send_copy'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  testWidgets('folds the full controls away until asked', (tester) async {
    var managing = false;
    late StateSetter rebuild;
    await pumpInSheet(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return QuickShareSheet(
            people: const [maya, leo],
            sharedKeys: const {'user_3'},
            onShare: (_) {},
            onManage: () => setState(() => managing = !managing),
            isManaging: managing,
            managePanel: const Text('all the controls'),
          );
        },
      ),
    );
    expect(find.text('all the controls'), findsNothing);

    // Tapping an already-shared person opens Manage access, and tapping them
    // again keeps it open instead of collapsing it (#6040).
    await tester.tap(key('quick_share_user_3'));
    await tester.pump();
    expect(find.text('all the controls'), findsOneWidget);

    await tester.tap(key('quick_share_user_3'));
    await tester.pump();
    expect(find.text('all the controls'), findsOneWidget);

    // The explicit Manage access row still toggles it shut and open.
    await tester.tap(key('share_manage'));
    await tester.pump();
    expect(find.text('all the controls'), findsNothing);

    rebuild(() => managing = true);
    await tester.pump();
    expect(find.text('all the controls'), findsOneWidget);
  });
}
