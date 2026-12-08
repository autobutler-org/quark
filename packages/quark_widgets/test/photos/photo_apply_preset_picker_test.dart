import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  final presets = [
    PhotoPreset(
      id: 'warm',
      name: 'Warm',
      adjustments: const PhotoAdjustments().withValue(
        PhotoAdjustment.tint,
        0.2,
      ),
    ),
    PhotoPreset(
      id: 'lift',
      name: 'Lift',
      adjustments: const PhotoAdjustments().withValue(
        PhotoAdjustment.shadows,
        0.4,
      ),
    ),
  ];

  Widget picker({
    List<PhotoPreset>? items,
    String? selectedId,
    bool asCopies = false,
    ValueChanged<String>? onSelected,
    ValueChanged<bool>? onAsCopiesChanged,
    VoidCallback? onApply,
  }) => PhotoApplyPresetPicker(
    photoCount: 50,
    presets: items ?? presets,
    selectedId: selectedId,
    asCopies: asCopies,
    onSelected: onSelected ?? (_) {},
    onAsCopiesChanged: onAsCopiesChanged ?? (_) {},
    onCancel: () {},
    onApply: onApply,
  );

  testBothViewports('lists the presets and both ways to save, and fits', (
    tester,
    size,
  ) async {
    await pumpAt(tester, picker(selectedId: 'warm'), size: size);
    expect(find.text('Apply a preset to 50 photos'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_apply_preset_warm')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('photo_apply_preset_over')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('photo_apply_preset_copies')),
      findsOneWidget,
    );
    expect(find.textContaining('reverted on its own'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('says how to make a preset when there are none', (
    tester,
    size,
  ) async {
    await pumpAt(tester, picker(items: const []), size: size);
    expect(find.textContaining('You have no presets yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('calls back with the preset, the save mode and Apply', (
    tester,
  ) async {
    final selected = <String>[];
    final copies = <bool>[];
    var applied = 0;
    await pumpAt(
      tester,
      picker(
        selectedId: 'warm',
        onSelected: selected.add,
        onAsCopiesChanged: copies.add,
        onApply: () => applied++,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photo_apply_preset_lift')));
    await tester.tap(find.byKey(const ValueKey('photo_apply_preset_copies')));
    await tester.tap(find.byKey(const ValueKey('photo_apply_preset_apply')));
    expect(selected, ['lift']);
    expect(copies, [true]);
    expect(applied, 1);
  });

  testWidgets('Apply is off until a preset is chosen', (tester) async {
    await pumpAt(tester, picker());
    final apply = tester.widget<FilledButton>(
      find.byKey(const ValueKey('photo_apply_preset_apply')),
    );
    expect(apply.onPressed, isNull);
  });
}
