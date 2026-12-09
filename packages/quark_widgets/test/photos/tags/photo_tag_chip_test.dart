import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/pump.dart';

const _own = PhotoTagItem(id: '1', name: 'beach');
const _theirs = PhotoTagItem(id: '2', name: 'sunset', ownerName: 'sam');

void main() {
  testBothViewports('shows an own tag with a remove button', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      Center(
        child: PhotoTagChip(tag: _own, onRemove: () => events.add('remove')),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('photo_tag_chip_1')), findsOneWidget);
    expect(find.text('beach'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('photo_tag_chip_remove_1')));
    expect(events, ['remove']);
  });

  testBothViewports('shows another account\'s tag read-only with its owner', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Center(
        child: PhotoTagChip(tag: _theirs, onRemove: () {}),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('sunset · sam'), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_tag_chip_remove_2')), findsNothing);
  });

  testWidgets('hides remove without a callback', (tester) async {
    await pumpAt(tester, const Center(child: PhotoTagChip(tag: _own)));

    expect(find.byKey(const ValueKey('photo_tag_chip_remove_1')), findsNothing);
  });

  testBothViewports('fits a long name in a narrow parent', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Center(
        child: SizedBox(
          width: 160,
          child: PhotoTagChip(
            tag: const PhotoTagItem(
              id: '3',
              name: 'a very long tag name that cannot fit',
              ownerName: 'someone',
            ),
          ),
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });
}
