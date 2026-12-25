import 'dart:io';

import 'package:flutter/services.dart';

/// Loads Geist, the app's font, so text in a `QuarkTheme` is as wide as on a
/// device. The test font draws every glyph a full em wide.
Future<void> loadGeist() async {
  final geist = FontLoader('packages/quark_widgets/Geist');
  for (final weight in const ['Regular', 'Medium', 'SemiBold']) {
    geist.addFont(
      File(
        'packages/quark_widgets/fonts/Geist-$weight.ttf',
      ).readAsBytes().then(ByteData.sublistView),
    );
  }
  await geist.load();
}
