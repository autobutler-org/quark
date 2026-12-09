import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/pump.dart';

const _filters = [
  PhotoFilterItem(id: 'favorites', label: 'Favorites', icon: QuarkIcons.star),
  PhotoFilterItem(id: 'tag:1', label: 'beach', icon: QuarkIcons.photo_tag),
  PhotoFilterItem(id: 'tag:2', label: 'grandma', icon: QuarkIcons.photo_tag),
  PhotoFilterItem(id: 'tag:3', label: 'garden', icon: QuarkIcons.photo_tag),
];

void main() {
  Future<void> pumpBar(
    WidgetTester tester, {
    List<PhotoFilterItem> filters = _filters,
    Size size = wideViewport,
    List<String>? events,
  }) {
    return pumpAt(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: PhotoFilterBar(
          filters: filters,
          onClear: (id) => events?.add('clear:$id'),
          onClearAll: () => events?.add('clearAll'),
        ),
      ),
      size: size,
    );
  }

  testBothViewports('shows every filter and clear-all', (tester, size) async {
    await pumpBar(tester, size: size);

    expect(tester.takeException(), isNull);
    for (final filter in _filters) {
      expect(find.byKey(ValueKey('photo_filter_${filter.id}')), findsOneWidget);
    }
    expect(
      find.byKey(const ValueKey('photo_filter_clear_all')),
      findsOneWidget,
    );
  });

  testWidgets('clears one filter and all of them', (tester) async {
    final events = <String>[];
    await pumpBar(tester, events: events);

    await tester.tap(find.byKey(const ValueKey('photo_filter_clear_tag:1')));
    await tester.tap(find.byKey(const ValueKey('photo_filter_clear_all')));
    expect(events, ['clear:tag:1', 'clearAll']);
  });

  testWidgets('offers no clear-all for a single filter', (tester) async {
    await pumpBar(tester, filters: _filters.take(1).toList());

    expect(
      find.byKey(const ValueKey('photo_filter_favorites')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('photo_filter_clear_all')), findsNothing);
  });

  testWidgets('takes no space without filters', (tester) async {
    await pumpBar(tester, filters: const []);

    expect(find.byType(InputChip), findsNothing);
    expect(tester.getSize(find.byType(PhotoFilterBar)), Size.zero);
  });
}
