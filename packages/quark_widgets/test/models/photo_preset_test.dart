import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('reads a preset as the Quark sends it', () {
    final preset = PhotoPreset.fromJson({
      'id': 'a1',
      'name': 'Warm',
      'adjustments': {'shadows': 0.3, 'tint': -0.1, 'whites': 0, 'blacks': 5},
    });
    expect(preset.id, 'a1');
    expect(preset.name, 'Warm');
    expect(preset.adjustments[PhotoAdjustment.shadows], 0.3);
    expect(preset.adjustments[PhotoAdjustment.tint], -0.1);
    expect(preset.adjustments[PhotoAdjustment.whites], 0);
    // Out of range is held to the slider's end.
    expect(preset.adjustments[PhotoAdjustment.blacks], 1);
  });

  test('adjustments survive a round trip', () {
    final adjustments = const PhotoAdjustments()
        .withValue(PhotoAdjustment.vibrance, 0.25)
        .withValue(PhotoAdjustment.localContrast, -0.5);
    expect(PhotoAdjustments.fromJson(adjustments.toJson()), adjustments);
  });

  test('renamed keeps the id and adjustments', () {
    const preset = PhotoPreset(
      id: 'a',
      name: 'Old',
      adjustments: PhotoAdjustments(),
    );
    final renamed = preset.renamed('New');
    expect(renamed.name, 'New');
    expect(renamed.id, 'a');
    expect(renamed, isNot(preset));
  });
}
