import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _collections = [
  BookCollectionItem(id: '1', name: 'Book club', bookCount: 4),
  BookCollectionItem(id: '2', name: 'To read on holiday', bookCount: 1),
  BookCollectionItem(id: '3', name: 'For the grandchildren', bookCount: 12),
];

Widget _sheet({
  List<BookCollectionItem> collections = _collections,
  Set<String> checkedIds = const {},
  Set<String> busyIds = const {},
  bool isLoading = false,
  String? error,
  VoidCallback? onRetry,
  void Function(BookCollectionItem, bool)? onToggle,
  VoidCallback? onNewCollection,
  VoidCallback? onDone,
}) => SingleChildScrollView(
  child: QuarkBookCollectionSheet(
    collections: collections,
    checkedIds: checkedIds,
    busyIds: busyIds,
    isLoading: isLoading,
    error: error,
    onRetry: onRetry,
    onToggle: onToggle ?? (_, _) {},
    onNewCollection: onNewCollection ?? () {},
    onDone: onDone ?? () {},
  ),
);

/// The add-to-collection sheet: a check on each collection that holds the
/// books, a tap that asks for the other state, New collection at the bottom,
/// and its loading and error states.
void main() {
  testBothViewports('checks the collections that hold the books', (
    tester,
    size,
  ) async {
    final toggled = <String>[];
    var made = 0;
    var done = 0;
    await pumpAt(
      tester,
      _sheet(
        checkedIds: const {'2'},
        onToggle: (c, checked) => toggled.add('${c.id} $checked'),
        onNewCollection: () => made++,
        onDone: () => done++,
      ),
      size: size,
    );

    expect(find.text('Book club'), findsOneWidget);
    expect(find.text('12 books'), findsOneWidget);
    final holiday = find.byKey(const ValueKey('book_collection_sheet_2'));
    expect(
      find.descendant(
        of: holiday,
        matching: find.byIcon(QuarkIcons.check_circle_outline),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('book_collection_sheet_1')))
          .height,
      greaterThanOrEqualTo(kMinInteractiveDimension),
    );

    await tester.tap(find.byKey(const ValueKey('book_collection_sheet_1')));
    await tester.tap(holiday);
    expect(toggled, ['1 true', '2 false']);

    // New collection comes after every collection.
    final newRow = find.byKey(const ValueKey('book_collection_sheet_new'));
    expect(
      tester.getTopLeft(newRow).dy,
      greaterThan(
        tester
            .getTopLeft(find.byKey(const ValueKey('book_collection_sheet_3')))
            .dy,
      ),
    );
    await tester.tap(newRow);
    await tester.tap(find.byKey(const ValueKey('book_collection_sheet_done')));
    expect(made, 1);
    expect(done, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a busy collection shows a spinner and takes no tap', (
    tester,
  ) async {
    final toggled = <String>[];
    await pumpAt(
      tester,
      _sheet(busyIds: const {'1'}, onToggle: (c, checked) => toggled.add(c.id)),
    );

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('book_collection_sheet_1')),
        matching: find.byType(QuarkLoader),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('book_collection_sheet_1')));
    expect(toggled, isEmpty);
  });

  testWidgets('with no collections it still offers a new one', (tester) async {
    await pumpAt(tester, _sheet(collections: const []));

    expect(find.textContaining('no collections yet'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_collection_sheet_new')),
      findsOneWidget,
    );
  });

  testWidgets('loading and error stand in for the list', (tester) async {
    await pumpAt(tester, _sheet(isLoading: true));
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('book_collection_sheet_1')), findsNothing);

    var retried = 0;
    await pumpAt(
      tester,
      _sheet(
        error: "Couldn't load your collections.",
        onRetry: () => retried++,
      ),
    );
    expect(find.text("Couldn't load your collections."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_collection_sheet_retry')));
    expect(retried, 1);
    expect(
      find.byKey(const ValueKey('book_collection_sheet_done')),
      findsOneWidget,
    );
  });
}
