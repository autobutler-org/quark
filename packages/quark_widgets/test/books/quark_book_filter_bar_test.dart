import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _drives = [
  BookDrive(id: 'internal', name: 'Built-in storage'),
  BookDrive(id: 'SN1', name: 'Photos drive'),
];

/// The Books filter chips: the status chips, the More filters menu's kind and
/// drive, and the chips wrapping rather than overflowing a phone.
void main() {
  Widget bar({
    BookStatusFilter status = BookStatusFilter.all,
    BookKindFilter kind = BookKindFilter.all,
    List<BookDrive> drives = _drives,
    String? drive,
    ValueChanged<BookStatusFilter>? onStatus,
    ValueChanged<BookKindFilter>? onKind,
    ValueChanged<String?>? onDrive,
  }) => Align(
    alignment: Alignment.topCenter,
    child: QuarkBookFilterBar(
      status: status,
      kind: kind,
      drives: drives,
      drive: drive,
      onStatus: onStatus ?? (_) {},
      onKind: onKind ?? (_) {},
      onDrive: onDrive ?? (_) {},
    ),
  );

  testBothViewports('every chip shows, wraps, and stays a large target', (
    tester,
    size,
  ) async {
    // Large text, the hardest case for a phone's width.
    await pumpAt(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.5)),
          child: bar(),
        ),
      ),
      size: size,
    );

    for (final s in BookStatusFilter.values) {
      final chip = find.byKey(ValueKey('book_filter_${s.name}'));
      expect(chip, findsOneWidget);
      expect(tester.getSize(chip).height, greaterThanOrEqualTo(48));
      expect(tester.getRect(chip).right, lessThanOrEqualTo(size.width));
    }
    final more = find.byKey(const ValueKey('book_filter_more'));
    expect(tester.getRect(more).right, lessThanOrEqualTo(size.width));
    expect(find.text('More filters'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a chip calls back with its status', (tester) async {
    final picked = <BookStatusFilter>[];
    await pumpAt(tester, bar(onStatus: picked.add));

    await tester.tap(find.byKey(const ValueKey('book_filter_reading')));
    await tester.tap(find.byKey(const ValueKey('book_filter_all')));
    expect(picked, [BookStatusFilter.reading, BookStatusFilter.all]);
  });

  testWidgets('More filters picks the kind and the drive', (tester) async {
    final kinds = <BookKindFilter>[];
    final drives = <String?>[];
    await pumpAt(tester, bar(onKind: kinds.add, onDrive: drives.add));

    await tester.tap(find.byKey(const ValueKey('book_filter_more')));
    await tester.pumpAndSettle();
    expect(find.text('All kinds'), findsOneWidget);
    expect(find.text('Audiobooks'), findsOneWidget);
    expect(find.text('Photos drive'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_filter_kind_audiobook')));
    await tester.pumpAndSettle();
    expect(kinds, [BookKindFilter.audiobook]);

    await tester.tap(find.byKey(const ValueKey('book_filter_more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_filter_kind_pdf')));
    await tester.pumpAndSettle();
    expect(kinds, [BookKindFilter.audiobook, BookKindFilter.pdf]);

    await tester.tap(find.byKey(const ValueKey('book_filter_more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book_filter_drive_SN1')));
    await tester.pumpAndSettle();
    expect(drives, ['SN1']);
  });

  testWidgets('one drive offers no drive choice', (tester) async {
    await pumpAt(tester, bar(drives: const [_driveOnly]));

    await tester.tap(find.byKey(const ValueKey('book_filter_more')));
    await tester.pumpAndSettle();
    expect(find.text('Books'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_filter_drive_all')), findsNothing);
  });

  testWidgets('More filters counts what is on', (tester) async {
    await pumpAt(tester, bar(kind: BookKindFilter.epub, drive: 'SN1'));

    expect(find.text('More filters (2)'), findsOneWidget);
  });

  testWidgets('settles under reduced motion', (tester) async {
    final picked = <BookStatusFilter>[];
    await pumpAt(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: bar(onStatus: picked.add),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('book_filter_finished')));
    // Nothing repeats: the bar settles.
    await tester.pumpAndSettle();
    expect(picked, [BookStatusFilter.finished]);
  });
}

const _driveOnly = BookDrive(id: 'internal', name: 'Built-in storage');
