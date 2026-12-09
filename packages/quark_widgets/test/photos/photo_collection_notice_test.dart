import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const message =
      'Private photos leave your library, search, albums and slideshows '
      'until you enter your password. Nothing is deleted, and other '
      "people's views don't change.";

  testBothViewports('shows the whole message, wrapped, beside its icon', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const PhotoCollectionNotice(
        key: ValueKey('notice'),
        icon: QuarkIcons.lock_outline,
        message: message,
      ),
      size: size,
    );

    expect(find.text(message), findsOneWidget);
    expect(find.byIcon(QuarkIcons.lock_outline), findsOneWidget);
    expect(find.byKey(const ValueKey('notice')), findsOneWidget);
    // Narrower than the card, the text wraps rather than overflowing.
    expect(tester.takeException(), isNull);
    final notice = tester.getSize(find.byType(PhotoCollectionNotice));
    expect(notice.width, lessThanOrEqualTo(size.width));
  });
}
