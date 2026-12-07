import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The support info a saved Quark cached on the device (#4543).
void main() {
  testBothViewports('shows every cached field and copies them all', (
    tester,
    size,
  ) async {
    final copied = <String>[];
    var closes = 0;
    await pumpAt(
      tester,
      SupportInfoDialog(
        name: 'Home',
        address: 'https://quark.local',
        remoteAddress: 'http://100.64.0.7:80',
        household: 'household-0123456789abcdef',
        nodeName: 'quark-abcd1234',
        onCopy: (text) async => copied.add(text),
        onClose: () => closes++,
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    for (final id in [
      'name',
      'address',
      'remote_address',
      'household',
      'node_name',
    ]) {
      expect(find.byKey(ValueKey('support_info_$id')), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('copy_button')));
    expect(copied, [
      'Name: Home\n'
          'Address: https://quark.local\n'
          'Remote address: http://100.64.0.7:80\n'
          'Household: household-0123456789abcdef\n'
          'Node name: quark-abcd1234',
    ]);
    await tester.tap(find.byKey(const ValueKey('support_info_close')));
    expect(closes, 1);
  });

  testWidgets('leaves out a field that was never cached', (tester) async {
    final copied = <String>[];
    await pumpAt(
      tester,
      SupportInfoDialog(
        name: 'Home',
        address: 'https://quark.local',
        household: 'household-0123456789abcdef',
        onCopy: (text) async => copied.add(text),
        onClose: () {},
      ),
    );
    expect(
      find.byKey(const ValueKey('support_info_remote_address')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('support_info_node_name')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('copy_button')));
    expect(copied, [
      'Name: Home\nAddress: https://quark.local\n'
          'Household: household-0123456789abcdef',
    ]);
  });

  testLargeText('survives large text', (tester, size) async {
    await pumpAt(
      tester,
      SupportInfoDialog(
        name: 'Home',
        address: 'https://quark.local',
        household: 'household-0123456789abcdef',
        nodeName: 'quark-abcd1234',
        onCopy: (_) async {},
        onClose: () {},
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });
}
