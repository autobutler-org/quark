/// [QuarkFileTree] renders rows, device dots and its loading, empty and error
/// states without overflowing, builds only the rows on screen, and follows
/// the tree keyboard pattern.
library;

import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _usb = QuarkFileTreeDevice(name: 'USB stick', color: Color(0xFF3366FF));
const _internal = QuarkFileTreeDevice(
  name: 'Internal',
  color: Color(0xFF22AA55),
);

/// A small in-memory tree: `docs/` holds `cv.pdf` and `old/`, which holds
/// `a.txt`; `notes.txt` sits at the root.
const Map<String, List<(String, QuarkFileKind)>> _children = {
  '': [('docs', QuarkFileKind.folder), ('notes.txt', QuarkFileKind.generic)],
  'docs': [
    ('docs/cv.pdf', QuarkFileKind.pdf),
    ('docs/old', QuarkFileKind.folder),
  ],
  'docs/old': [('docs/old/a.txt', QuarkFileKind.generic)],
};

List<QuarkFileTreeItem> _flatten(Set<String> expanded) {
  final out = <QuarkFileTreeItem>[];
  void walk(String parent, int depth) {
    for (final (id, kind)
        in _children[parent] ?? const <(String, QuarkFileKind)>[]) {
      final isOpen = expanded.contains(id);
      out.add(
        QuarkFileTreeNode(
          id: id,
          depth: depth,
          name: id.split('/').last,
          kind: kind,
          isExpanded: isOpen,
        ),
      );
      if (isOpen) walk(id, depth + 1);
    }
  }

  walk('', 0);
  return out;
}

/// Holds the expanded set the way a page's controller does, and records what
/// the tree asked for.
class _Harness extends StatefulWidget {
  const _Harness({required this.events, this.initiallyExpanded = const {}});

  final List<String> events;
  final Set<String> initiallyExpanded;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late final Set<String> _expanded = {...widget.initiallyExpanded};
  String? _selected;

  @override
  Widget build(BuildContext context) => QuarkFileTree(
    items: _flatten(_expanded),
    selectedId: _selected,
    onToggle: (id) {
      widget.events.add('toggle:$id');
      setState(() {
        if (!_expanded.remove(id)) _expanded.add(id);
      });
    },
    onOpen: (id) {
      widget.events.add('open:$id');
      setState(() => _selected = id);
    },
    onContextMenu: (id, _) => widget.events.add('menu:$id'),
  );
}

Future<void> _focusTree(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.pump();
}

Finder _row(String id) => find.byKey(ValueKey('file_tree_row_$id'));

void main() {
  testBothViewports('draws rows, chevrons and device dots', (
    tester,
    size,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpAt(
      tester,
      QuarkFileTree(
        items: const [
          QuarkFileTreeNode(
            id: 'docs',
            depth: 0,
            name: 'docs',
            kind: QuarkFileKind.folder,
            isExpanded: true,
            devices: [_internal, _usb],
          ),
          QuarkFileTreeNode(
            id: 'docs/a-very-long-file-name-that-will-not-fit-anywhere.pdf',
            depth: 12,
            name: 'a-very-long-file-name-that-will-not-fit-anywhere.pdf',
            kind: QuarkFileKind.pdf,
            devices: [_usb],
          ),
          QuarkFileTreeNode(
            id: 'loading',
            depth: 0,
            name: 'loading',
            kind: QuarkFileKind.folder,
            isExpanded: true,
            isLoading: true,
          ),
          QuarkFileTreeMessage(
            id: 'loading#error',
            depth: 1,
            parentId: 'loading',
            message: "Couldn't load this folder.",
            isError: true,
          ),
        ],
        onToggle: (_) {},
        onOpen: (_) {},
        onRetryFolder: (_) {},
        trailingBuilder: (context, node) => const Icon(QuarkIcons.more_vert),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('docs'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.expand_more), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byIcon(QuarkIcons.more_vert), findsNWidgets(3));
    expect(
      find.byKey(const ValueKey('file_tree_retry_loading')),
      findsOneWidget,
    );
    expect(
      tester.getSemantics(_row('docs')).label,
      contains('On Internal, USB stick'),
    );
    handle.dispose();
  });

  testLargeText('keeps rows readable at large text', (tester, size) async {
    await pumpAt(tester, _Harness(events: []), size: size);
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(_row('docs')).height,
      greaterThanOrEqualTo(kMinInteractiveDimension),
    );
  });

  testBothViewports('shows the loading, error and empty states', (
    tester,
    size,
  ) async {
    var retried = 0;
    Widget tree({bool isLoading = false, String? error}) => QuarkFileTree(
      items: const [],
      isLoading: isLoading,
      error: error,
      onRetry: () => retried++,
      onToggle: (_) {},
      onOpen: (_) {},
      emptySubtext: 'Upload something.',
    );

    await pumpAt(tester, tree(isLoading: true), size: size);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(tester, tree(error: "Couldn't load your files."), size: size);
    expect(find.text("Couldn't load your files."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('file_tree_retry_root')));
    expect(retried, 1);

    await pumpAt(tester, tree(), size: size);
    expect(find.text('No files yet'), findsOneWidget);
    expect(find.text('Upload something.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap toggles a folder and opens a file', (tester) async {
    final events = <String>[];
    await pumpAt(tester, _Harness(events: events));

    await tester.tap(_row('docs'));
    await tester.pump();
    await tester.tap(_row('docs/cv.pdf'));
    await tester.pump();

    expect(events, ['toggle:docs', 'open:docs/cv.pdf']);
  });

  testWidgets('the keyboard walks the tree', (tester) async {
    final events = <String>[];
    await pumpAt(tester, _Harness(events: events));
    await _focusTree(tester);

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    // Right expands docs, Right again steps into it, Down reaches old/.
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.space);
    // Left from old/ collapses it, Left again steps out to docs.
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.end);
    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.home);
    await press(LogicalKeyboardKey.contextMenu);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await press(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);

    expect(events, [
      'toggle:docs',
      'open:docs/cv.pdf',
      'toggle:docs/old',
      'toggle:docs/old',
      'toggle:docs',
      'open:notes.txt',
      'menu:docs',
      'menu:docs',
    ]);
  });

  testWidgets('rows report their state to a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, _Harness(events: [], initiallyExpanded: {'docs'}));
    await _focusTree(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    final docs = tester.getSemantics(_row('docs')).flagsCollection;
    expect(docs.isExpanded, Tristate.isTrue);
    final old = tester.getSemantics(_row('docs/old')).flagsCollection;
    expect(old.isExpanded, Tristate.isFalse);
    final cv = tester.getSemantics(_row('docs/cv.pdf')).flagsCollection;
    expect(cv.isSelected, Tristate.isTrue);
    expect(cv.isFocused, Tristate.isTrue);
    handle.dispose();
  });

  testWidgets('a huge folder builds only the rows on screen', (tester) async {
    const count = 50000;
    final items = [
      for (var i = 0; i < count; i++)
        QuarkFileTreeNode(
          id: 'big/$i',
          depth: 1,
          name: 'file $i',
          kind: QuarkFileKind.generic,
        ),
    ];
    final opened = <String>[];
    await pumpAt(
      tester,
      QuarkFileTree(items: items, onToggle: (_) {}, onOpen: opened.add),
    );

    final built = find.textContaining('file ').evaluate().length;
    expect(built, lessThan(60));

    await _focusTree(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(find.text('file ${count - 1}'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(opened, ['big/${count - 1}']);
  });

  testWidgets('focus follows the selected file', (tester) async {
    Widget tree(String? selected) => QuarkFileTree(
      items: _flatten({'docs'}),
      selectedId: selected,
      onToggle: (_) {},
      onOpen: (_) {},
    );
    await pumpAt(tester, tree(null));
    await pumpAt(tester, tree('docs/old'));
    await _focusTree(tester);
    final handle = tester.ensureSemantics();
    await tester.pump();
    expect(
      tester.getSemantics(_row('docs/old')).flagsCollection.isFocused,
      Tristate.isTrue,
    );
    handle.dispose();
  });
}
