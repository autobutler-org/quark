import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _targets = [
  CastTarget(id: 'living', name: 'Living room TV'),
  CastTarget(id: 'bedroom', name: 'Bedroom TV'),
];

void main() {
  testBothViewports('lists every TV, with no remote to go back to', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      CastTargetPicker(targets: _targets, onSelected: (_) {}),
      size: size,
    );

    expect(find.text('Living room TV'), findsOneWidget);
    expect(find.text('Bedroom TV'), findsOneWidget);
    expect(find.byKey(const ValueKey('cast_open_remote')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports the TV picked and the way back to the remote', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      CastTargetPicker(
        targets: _targets,
        castingTo: 'Bedroom TV',
        onSelected: log.add,
        onOpenRemote: () => log.add('remote'),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('cast_target_living')));
    await tester.tap(find.byKey(const ValueKey('cast_open_remote')));

    expect(log, ['living', 'remote']);
  });

  testWidgets('takes no second pick while one is starting', (tester) async {
    final log = <String>[];
    await pumpAt(
      tester,
      CastTargetPicker(
        targets: _targets,
        startingId: 'living',
        onSelected: log.add,
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast_target_bedroom')));

    expect(log, isEmpty);
  });

  testWidgets('shows why a cast could not start', (tester) async {
    await pumpAt(
      tester,
      CastTargetPicker(
        targets: _targets,
        error: 'The TV did not answer.',
        onSelected: (_) {},
      ),
    );

    expect(find.text('The TV did not answer.'), findsOneWidget);
  });
}
