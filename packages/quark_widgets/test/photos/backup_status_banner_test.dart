import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('renders safe and pending banners without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          BackupStatusBanner(
            headline: 'All 4,212 photos on this phone are safe · 2 hours ago',
            tone: BackupStatusTone.safe,
            onTap: () {},
          ),
          BackupStatusBanner(
            headline: '38 not yet on your Quark',
            tone: BackupStatusTone.warning,
            pendingLabel: '38 not yet',
            onTap: () {},
            onTapPending: () {},
          ),
        ],
      ),
      size: size,
    );

    expect(
      find.text('All 4,212 photos on this phone are safe · 2 hours ago'),
      findsOneWidget,
    );
    expect(find.text('38 not yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('banner and pending chip invoke separate callbacks', (
    tester,
  ) async {
    var bannerTaps = 0;
    var pendingTaps = 0;
    await pumpAt(
      tester,
      BackupStatusBanner(
        headline: '38 not yet on your Quark',
        tone: BackupStatusTone.warning,
        pendingLabel: '38 not yet',
        onTap: () => bannerTaps++,
        onTapPending: () => pendingTaps++,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('backup_status_banner')));
    await tester.tap(
      find.byKey(const ValueKey('backup_status_banner_pending')),
    );
    expect(bannerTaps, 1);
    expect(pendingTaps, 1);
  });
}
