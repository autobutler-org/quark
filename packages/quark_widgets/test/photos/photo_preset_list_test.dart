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
      name: 'A long preset name that has to fit on a phone screen',
      adjustments: const PhotoAdjustments().withValue(
        PhotoAdjustment.shadows,
        0.4,
      ),
    ),
  ];

  Widget list({
    List<PhotoPreset>? items,
    bool isLoading = false,
    String? error,
    VoidCallback? onSave,
    ValueChanged<PhotoPreset>? onApply,
    ValueChanged<PhotoPreset>? onRename,
    ValueChanged<PhotoPreset>? onDelete,
  }) => SingleChildScrollView(
    child: PhotoPresetList(
      presets: items ?? presets,
      isLoading: isLoading,
      error: error,
      onSave: onSave,
      onApply: onApply ?? (_) {},
      onRename: onRename ?? (_) {},
      onDelete: onDelete ?? (_) {},
    ),
  );

  testBothViewports('lists each preset and fits', (tester, size) async {
    await pumpAt(tester, list(onSave: () {}), size: size);
    expect(find.byKey(const ValueKey('photo_preset_warm')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_preset_lift')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_preset_save')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows loading, error and empty states', (
    tester,
    size,
  ) async {
    await pumpAt(tester, list(items: const [], isLoading: true), size: size);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(tester.widget<QuarkLoader>(find.byType(QuarkLoader)).size, 20);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await pumpAt(
      tester,
      list(items: const [], error: 'No presets'),
      size: size,
    );
    expect(find.text('No presets'), findsOneWidget);
    await pumpAt(tester, list(items: const []), size: size);
    expect(find.textContaining('Save the sliders as a preset'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a preset applies it; Save is off without onSave', (
    tester,
  ) async {
    final applied = <String>[];
    await pumpAt(tester, list(onApply: (p) => applied.add(p.id)));
    await tester.tap(find.byKey(const ValueKey('photo_preset_warm')));
    expect(applied, ['warm']);
    final save = tester.widget<ButtonStyleButton>(
      find.byKey(const ValueKey('photo_preset_save')),
    );
    expect(save.onPressed, isNull);
  });

  testWidgets('the menu renames and deletes', (tester) async {
    final renamed = <String>[];
    final deleted = <String>[];
    await pumpAt(
      tester,
      list(
        onRename: (p) => renamed.add(p.id),
        onDelete: (p) => deleted.add(p.id),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photo_preset_menu_warm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo_preset_rename_warm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo_preset_menu_lift')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo_preset_delete_lift')));
    await tester.pumpAndSettle();
    expect(renamed, ['warm']);
    expect(deleted, ['lift']);
  });
}
