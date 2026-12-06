import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('starts at zero and reads every field the Quark expects', () {
    const none = PhotoAdjustments();
    expect(none.isIdentity, isTrue);
    expect(none.toJson(), {
      'highlights': 0.0,
      'shadows': 0.0,
      'whites': 0.0,
      'blacks': 0.0,
      'localContrast': 0.0,
      'vibrance': 0.0,
      'tint': 0.0,
    });
  });

  test('sets, clamps and clears a value', () {
    final lifted = const PhotoAdjustments()
        .withValue(PhotoAdjustment.shadows, 0.4)
        .withValue(PhotoAdjustment.tint, -3);
    expect(lifted[PhotoAdjustment.shadows], 0.4);
    expect(lifted[PhotoAdjustment.tint], -1);
    expect(lifted.isIdentity, isFalse);
    expect(lifted.toJson()['tint'], -1);

    final cleared = lifted
        .withValue(PhotoAdjustment.shadows, 0)
        .withValue(PhotoAdjustment.tint, 0);
    expect(cleared.isIdentity, isTrue);
    expect(cleared, const PhotoAdjustments());
    expect(cleared.hashCode, const PhotoAdjustments().hashCode);
  });
}
