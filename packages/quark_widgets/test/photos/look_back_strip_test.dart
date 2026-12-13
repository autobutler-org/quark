import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _years = [
  LookBackYear(
    yearsAgo: 1,
    photos: [
      PhotoItem(id: 'a', name: 'a.jpg'),
      PhotoItem(id: 'b', name: 'b.jpg'),
    ],
  ),
  LookBackYear(
    yearsAgo: 3,
    photos: [PhotoItem(id: 'c', name: 'c.jpg')],
  ),
];

Widget _thumbnail(BuildContext context, PhotoItem photo) =>
    ColoredBox(color: const Color(0xFF808080), child: Text(photo.id));

/// The look-back row at the top of Photos (#3497).
void main() {
  testBothViewports('labels each year and lays out without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Column(
        children: [
          LookBackStrip(
            years: _years,
            thumbnailBuilder: _thumbnail,
            onOpen: (_) {},
            onDismiss: (_) {},
          ),
        ],
      ),
      size: size,
    );

    expect(find.text('Looking back'), findsOneWidget);
    expect(find.text('1 year ago'), findsOneWidget);
    expect(find.text('3 years ago'), findsOneWidget);
    expect(find.byKey(const ValueKey('look_back_year_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('look_back_photo_a')), findsOneWidget);
    expect(find.byKey(const ValueKey('look_back_dismiss_a')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap opens the photo and the close button dismisses it', (
    tester,
  ) async {
    final opened = <String>[];
    final dismissed = <String>[];
    await pumpAt(
      tester,
      LookBackStrip(
        years: _years,
        thumbnailBuilder: _thumbnail,
        onOpen: (photo) => opened.add(photo.id),
        onDismiss: (photo) => dismissed.add(photo.id),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('look_back_photo_b')));
    await tester.tap(find.byKey(const ValueKey('look_back_dismiss_a')));
    await tester.pump();

    expect(opened, ['b']);
    expect(dismissed, ['a']);
  });

  testWidgets('without onDismiss there are no close buttons', (tester) async {
    await pumpAt(
      tester,
      LookBackStrip(
        years: _years,
        thumbnailBuilder: _thumbnail,
        onOpen: (_) {},
      ),
    );

    expect(find.byKey(const ValueKey('look_back_dismiss_a')), findsNothing);
  });

  test('a year reads as a reader says it', () {
    expect(const LookBackYear(yearsAgo: 1, photos: []).label, '1 year ago');
    expect(const LookBackYear(yearsAgo: 5, photos: []).label, '5 years ago');
  });
}
