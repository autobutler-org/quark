// cspell:ignore opds OPDS KOReader Kobo Symfonium Amperfy
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const sampleDevices = [
    OpdsDeviceItem(
      id: '1',
      label: 'Kindle Paperwhite',
      prefix: 'K7M9',
      createdLabel: '2 days ago',
      lastUsedLabel: 'Last used 5m ago',
    ),
    OpdsDeviceItem(
      id: '2',
      label: 'Kobo Clara',
      prefix: 'R3WT',
      createdLabel: '1 week ago',
      lastUsedLabel: 'Never used',
    ),
  ];

  testBothViewports(
    'OpdsSetupSectionCard renders devices cleanly and meets tap targets',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: OpdsSetupSectionCard(
              devices: sampleDevices,
              onAddDevice: () {},
              onRemoveDevice: (_) {},
              onShowGuides: () {},
            ),
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('opds_setup_card')), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_device_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_device_2')), findsOneWidget);
      expect(find.text('Reading apps & e-readers'), findsOneWidget);
      expect(find.text('Kindle Paperwhite'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testBothViewports('OpdsSetupSectionCard renders empty state cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: OpdsSetupSectionCard(
            devices: const [],
            onAddDevice: () {},
            onRemoveDevice: (_) {},
          ),
        ),
      ),
      size: size,
    );

    expect(
      find.textContaining('No reading apps connected yet'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('opds_setup_add')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('OpdsSetupSectionCard fires add, remove, guide, and retry', (
    tester,
  ) async {
    var added = 0;
    var guides = 0;
    var retried = 0;
    String? removed;

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: OpdsSetupSectionCard(
          devices: sampleDevices,
          onAddDevice: () => added++,
          onRemoveDevice: (id) => removed = id,
          onShowGuides: () => guides++,
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('opds_setup_add')));
    await tester.tap(find.byKey(const ValueKey('opds_setup_show_guides')));
    await tester.tap(find.byKey(const ValueKey('opds_setup_remove_2')));
    await tester.pump();

    expect(added, 1);
    expect(guides, 1);
    expect(removed, '2');

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: OpdsSetupSectionCard(
          devices: const [],
          error: "Couldn't load your reading apps.",
          onAddDevice: () {},
          onRemoveDevice: (_) {},
          onRetry: () => retried++,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('opds_setup_retry')));
    await tester.pump();
    expect(retried, 1);
  });

  testWidgets('OpdsSetupSectionCard shows loader while loading', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: OpdsSetupSectionCard(
          devices: const [],
          isLoading: true,
          onAddDevice: () {},
          onRemoveDevice: (_) {},
        ),
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  testBothViewports(
    'OpdsSetupSectionCard with music copy uses music words and keys',
    (tester, size) async {
      String? removed;
      var added = false;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: OpdsSetupSectionCard(
              copy: DeviceAppCopy.musicApps,
              devices: sampleDevices,
              onAddDevice: () => added = true,
              onRemoveDevice: (id) => removed = id,
              onShowGuides: () {},
            ),
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('music_apps_card')), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_card')), findsNothing);
      expect(find.text('Music player apps'), findsOneWidget);
      expect(find.text('Reading apps & e-readers'), findsNothing);
      expect(find.text('Add music app'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music_apps_show_guides')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('music_apps_remove_2')));
      await tester.tap(find.byKey(const ValueKey('music_apps_add')));
      expect(removed, '2');
      expect(added, isTrue);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('OpdsSetupSectionCard with music copy shows its empty text', (
    tester,
  ) async {
    await pumpAt(
      tester,
      OpdsSetupSectionCard(
        copy: DeviceAppCopy.musicApps,
        devices: const [],
        onAddDevice: () {},
        onRemoveDevice: (_) {},
      ),
    );
    expect(find.textContaining('No music apps connected yet'), findsOneWidget);
  });

  testBothViewports(
    'OpdsSetupSectionCard starts a network drive row with what it may do',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: OpdsSetupSectionCard(
            copy: DeviceAppCopy.networkDrive,
            devices: const [
              OpdsDeviceItem(
                id: '1',
                label: 'Work laptop',
                prefix: 'R3WT',
                createdLabel: '1 week ago',
                lastUsedLabel: 'Never used',
                accessLabel: 'View only',
              ),
            ],
            onAddDevice: () {},
            onRemoveDevice: (_) {},
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('network_drive_card')), findsOneWidget);
      expect(
        find.text('View only · R3WT•••• · Added 1 week ago · Never used'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('network_drive_show_guides')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
