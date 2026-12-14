import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _watched = TheaterTileItem(
  id: 'heist',
  title: 'Heist',
  subtitle: '2019',
  watched: true,
);

const _started = TheaterTileItem(
  id: 'arrival',
  title: 'Arrival',
  progress: 29 / 116,
);

const _longTitle = TheaterTileItem(
  id: 'long',
  title:
      'A film with a title so long it could never fit under one poster on '
      'any screen at all',
  subtitle: 'A second line that is also far too long to fit',
);

Widget _tile(TheaterTileItem item, {VoidCallback? onTap}) => Align(
  alignment: Alignment.topLeft,
  child: SizedBox(
    width: 160,
    child: TheaterPosterTile(item: item, onTap: onTap ?? () {}),
  ),
);

void main() {
  testBothViewports('shows the title, the second line and a watched check', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _tile(_watched), size: size);

    expect(tester.takeException(), isNull);
    expect(find.text('Heist'), findsOneWidget);
    expect(find.text('2019'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.check), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testBothViewports('shows a bar for a film part way through', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _tile(_started), size: size);

    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(29 / 116, 0.001));
    expect(find.byIcon(QuarkIcons.check), findsNothing);
  });

  testBothViewports('a long title wraps to two lines without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _tile(_longTitle), size: size);
    expect(tester.takeException(), isNull);
  });

  testWidgets('draws the poster the builder gives', (tester) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 160,
          child: TheaterPosterTile(
            item: _watched,
            onTap: () {},
            posterBuilder: (context, item) =>
                Text('poster ${item.id}', key: const ValueKey('poster')),
          ),
        ),
      ),
    );
    expect(find.text('poster heist'), findsOneWidget);
  });

  testWidgets('tapping the tile opens it', (tester) async {
    var taps = 0;
    await pumpAt(tester, _tile(_watched, onTap: () => taps++));
    await tester.tap(find.byKey(const ValueKey('theater_tile_heist')));
    expect(taps, 1);
  });

  testWidgets('a watched title shows its check and no bar', (tester) async {
    await pumpAt(
      tester,
      _tile(
        const TheaterTileItem(
          id: 'show',
          title: 'Harbor',
          watched: true,
          progress: 1,
        ),
      ),
    );
    expect(find.byIcon(QuarkIcons.check), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
}
