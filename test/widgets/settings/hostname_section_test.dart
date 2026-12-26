import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/hostname_controller.dart';
import 'package:quark/models/hostname_status.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/hostname_field.dart';
import 'package:quark/widgets/settings/hostname_section.dart';

import '../../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #2344: the device name section is there only on a Quark that can be
/// renamed, and a rename made in it moves the app's saved address.
void main() {
  final section = find.byKey(const ValueKey('hostname_section'));
  final field = find.byKey(const ValueKey('hostname_field'));
  final save = find.byKey(const ValueKey('hostname_save'));
  final renamed = find.byKey(const ValueKey('hostname_renamed'));

  Future<List<String>> pumpSection(
    WidgetTester tester,
    Size size, {
    required Future<HostnameStatus> Function() getStatus,
    Future<HostnameStatus> Function(String name)? setHostname,
    String title = 'Device name',
  }) async {
    setViewport(tester, size);
    final moves = <String>[];
    final controller = HostnameController(
      getStatus: getStatus,
      setHostname:
          setHostname ??
          (name) async => HostnameStatus(available: true, hostname: name),
      events: const Stream<FileEvent>.empty(),
      activeHost: () => 'https://quark.local',
      moveHost: (from, to) async => moves.add('$from -> $to'),
      pageUri: () => Uri.parse('file:///app'),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              HostnameSection(controller: controller, title: title),
              const Text('after'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return moves;
  }

  for (final (label, size) in [
    ('narrow', narrowViewport),
    ('wide', wideViewport),
  ]) {
    testWidgets('lays out without overflow ($label)', (tester) async {
      await pumpSection(
        tester,
        size,
        getStatus: () async =>
            const HostnameStatus(available: true, hostname: 'quark'),
      );
      expect(section, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'explains why device name cannot be changed in multi-instance mode at $size',
      (tester) async {
        await pumpSection(
          tester,
          size,
          getStatus: () async => const HostnameStatus(
            available: false,
            reason: HostnameStatus.multiInstance,
            hostname: 'quark-pod-1',
          ),
        );

        expect(tester.takeException(), isNull);
        expect(section, findsOneWidget);
        expect(
          find.byKey(const ValueKey('hostname_unavailable')),
          findsOneWidget,
        );
        expect(find.text('quark-pod-1'), findsOneWidget);
        expect(
          find.text(Errors.hostnameUnavailable(HostnameStatus.multiInstance)),
          findsOneWidget,
        );
        expect(find.byType(HostnameField), findsNothing);
        expect(save, findsNothing);
      },
    );
  }

  // shared_host (#5458) is a Quark beside other services on a computer it
  // does not manage, as under the NixOS service module.
  for (final reason in ['unsupported_os', 'shared_host']) {
    testWidgets("absent on a Quark that can't be renamed ($reason)", (
      tester,
    ) async {
      await pumpSection(
        tester,
        wideViewport,
        getStatus: () async =>
            HostnameStatus(available: false, reason: reason, hostname: 'quark'),
      );

      expect(tester.takeException(), isNull);
      expect(section, findsNothing);
      expect(find.byType(HostnameField), findsNothing);
      expect(find.text('Device name'), findsNothing);
      expect(
        tester
            .getSize(find.byType(HostnameSection, skipOffstage: false))
            .height,
        0,
      );
    });
  }

  testWidgets("absent when the Quark can't be asked", (tester) async {
    await pumpSection(
      tester,
      wideViewport,
      getStatus: () async => throw const ApiException(404, 'load'),
    );

    expect(tester.takeException(), isNull);
    expect(section, findsNothing);
    expect(find.byType(HostnameField), findsNothing);
    expect(
      tester.getSize(find.byType(HostnameSection, skipOffstage: false)).height,
      0,
    );
  });

  testWidgets('renames the Quark and moves the saved address', (tester) async {
    final moves = await pumpSection(
      tester,
      wideViewport,
      title: 'Name this Quark',
      getStatus: () async =>
          const HostnameStatus(available: true, hostname: 'quark'),
    );

    expect(tester.takeException(), isNull);
    expect(section, findsOneWidget);
    expect(find.text('Name this Quark'), findsOneWidget);
    expect(tester.widget<TextFormField>(field).controller?.text, 'quark');

    await tester.enterText(field, 'kitchen');
    await tester.pump();
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(moves, ['https://quark.local -> https://kitchen.local']);
    expect(
      tester.widget<Text>(renamed).data,
      'This Quark is now at kitchen.local.',
    );
    expect(tester.widget<TextFormField>(field).controller?.text, 'kitchen');
  });

  testWidgets('a refused rename says why and moves nothing', (tester) async {
    final moves = await pumpSection(
      tester,
      wideViewport,
      getStatus: () async =>
          const HostnameStatus(available: true, hostname: 'quark'),
      setHostname: (name) async =>
          throw const MessageException("this Quark can't be renamed"),
    );

    await tester.enterText(field, 'kitchen');
    await tester.pump();
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text("This Quark can't be renamed."), findsOneWidget);
    expect(renamed, findsNothing);
    expect(moves, isEmpty);
  });
}
