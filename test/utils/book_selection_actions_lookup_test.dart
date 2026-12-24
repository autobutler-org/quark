import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/book_selection_actions.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const start = BookLocator(chapter: 0);
  BookSelection selectionOf(String text) => BookSelection(
    range: BookLocatorRange(start: start, end: start),
    text: text,
  );

  testWidgets(
    'offers Look up after Highlight and Note for 1 to 4 word selections',
    (tester) async {
      late List<BookSelectionAction> actions;
      final log = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              actions = buildBookSelectionActions(
                context,
                selection: selectionOf('“running,”¹'),
                onAfterAction: () => log.add('clear'),
                onHighlight: (_) => log.add('highlight'),
                onNote: (_) => log.add('note'),
                onLookUp: (text) => log.add('lookup:$text'),
                onSearchInBook: (_) => log.add('searchBook'),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      final ids = [for (final a in actions) a.id];
      expect(ids.take(6).toList(), [
        'highlight',
        'note',
        'look_up',
        'copy',
        'search_in_book',
        'search_web',
      ]);

      actions.firstWhere((a) => a.id == 'look_up').onPressed();
      expect(log, ['clear', 'lookup:“running,”¹']);
    },
  );

  testWidgets('omits Look up for long paragraph selections', (tester) async {
    late List<BookSelectionAction> actions;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            actions = buildBookSelectionActions(
              context,
              selection: selectionOf(
                'Call me Ishmael. Some years ago—never mind how long precisely.',
              ),
              onAfterAction: () {},
              onLookUp: (_) {},
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(actions.any((a) => a.id == 'look_up'), isFalse);
  });
}
