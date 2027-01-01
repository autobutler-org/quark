import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _location = ValueKey('settings_download_remove_location');
const _camera = ValueKey('settings_download_remove_camera');

/// The Settings section choosing what a downloaded photo loses (#4496).
void main() {
  testBothViewports('shows both switches and reports each flip', (
    tester,
    size,
  ) async {
    final location = <bool>[];
    final camera = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: DownloadPrivacySetting(
          removeLocation: true,
          removeCamera: false,
          onRemoveLocationChanged: location.add,
          onRemoveCameraChanged: camera.add,
        ),
      ),
      size: size,
    );

    expect(find.text('Remove location from photos I download'), findsOneWidget);
    expect(
      find.text(
        'Strips GPS location from downloaded JPEG, PNG, and WebP copies only. '
        'Originals on Quark stay unchanged.',
      ),
      findsOneWidget,
    );
    expect(find.text('Also remove camera details'), findsOneWidget);
    expect(
      find.text('Strips camera and lens model and serial numbers.'),
      findsOneWidget,
    );
    expect(tester.widget<SettingsRow>(find.byKey(_location)).value, isTrue);
    expect(tester.widget<SettingsRow>(find.byKey(_camera)).value, isFalse);

    await tester.tap(find.byKey(_location));
    await tester.tap(find.byKey(_camera));
    await tester.pump();

    expect(location, [false]);
    expect(camera, [true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a null callback disables its switch', (tester) async {
    await pumpAt(
      tester,
      const DownloadPrivacySetting(removeLocation: false, removeCamera: true),
    );

    expect(tester.widget<SettingsRow>(find.byKey(_location)).onChanged, isNull);
    expect(tester.widget<SettingsRow>(find.byKey(_camera)).onChanged, isNull);
  });
}
