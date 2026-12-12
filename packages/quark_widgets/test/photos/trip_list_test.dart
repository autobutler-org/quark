import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _trips = [
  TripItem(
    id: '2025-06-12',
    title: 'A very long trip name that has to wrap or be cut short somewhere',
    subtitle: '12–19 Jun 2025 · 340 photos',
  ),
  TripItem(
    id: '2024-08-02',
    title: 'Hills',
    subtitle: '2–5 Aug 2024 · 58 photos',
    hidden: true,
  ),
];

Widget _list({
  List<TripItem> trips = _trips,
  ValueChanged<String>? onOpen,
  bool isLoading = false,
  String? error,
  Widget? header,
}) => TripList(
  trips: trips,
  coverBuilder: (context, trip) => const ColoredBox(color: Colors.grey),
  onOpen: onOpen ?? (_) {},
  emptyMessage: 'No trips yet.',
  isLoading: isLoading,
  error: error,
  header: header,
);

void main() {
  testBothViewports('lists every trip with its header and lays out', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _list(header: const Text('home note')), size: size);

    expect(find.text('home note'), findsOneWidget);
    expect(find.text('Hills'), findsOneWidget);
    expect(find.text('12–19 Jun 2025 · 340 photos'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('marks a hidden trip', (tester) async {
    await pumpAt(tester, _list());

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('trip_2024-08-02')),
        matching: find.byTooltip('Hidden'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('trip_2025-06-12')),
        matching: find.byTooltip('Hidden'),
      ),
      findsNothing,
    );
  });

  testWidgets('a tap opens the trip by id', (tester) async {
    final opened = <String>[];
    await pumpAt(tester, _list(onOpen: opened.add));

    await tester.tap(find.byKey(const ValueKey('trip_2024-08-02')));

    expect(opened, ['2024-08-02']);
  });

  testWidgets('shows loading, empty and error states', (tester) async {
    await pumpAt(tester, _list(trips: const [], isLoading: true));
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(tester, _list(trips: const []));
    expect(find.byKey(const ValueKey('trip_list_empty')), findsOneWidget);

    await pumpAt(tester, _list(error: "Couldn't load your trips."));
    expect(find.byKey(const ValueKey('trip_list_error')), findsOneWidget);
    expect(find.text('Hills'), findsNothing);
  });
}
