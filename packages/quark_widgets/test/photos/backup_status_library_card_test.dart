import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('renders library name, kind, headline, detail, and badge', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const BackupStatusLibraryCard(
        library: BackupStatusLibraryItem(
          id: 'album-9',
          name: 'Summer trip',
          kindLabel: 'Shared album',
          headline: '12 not yet on your Quark',
          detail: '248 of 260 photos are safe · Shared by bob',
          tone: BackupStatusTone.warning,
          pendingLabel: '12 not yet',
          selected: true,
        ),
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('backup_status_library_card_album-9')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('backup_status_library_headline_album-9')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('backup_status_library_pending_album-9')),
      findsOneWidget,
    );
    expect(find.text('Summer trip'), findsOneWidget);
    expect(find.text('Shared album'), findsOneWidget);
    expect(find.text('12 not yet on your Quark'), findsOneWidget);
  });

  testWidgets('invokes onTap when tapped', (tester) async {
    var tapped = 0;
    await pumpAt(
      tester,
      BackupStatusLibraryCard(
        library: const BackupStatusLibraryItem(
          id: 'personal',
          name: 'Personal library',
          kindLabel: 'Personal library',
          headline: 'All 420 photos are safe',
          tone: BackupStatusTone.safe,
        ),
        onTap: () => tapped++,
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('backup_status_library_card_personal')),
    );
    expect(tapped, 1);
  });
}
