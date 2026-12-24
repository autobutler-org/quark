import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Voice picker sheet for Read Aloud (#4912): renders on-device voices,
/// selection state, sample playback, Show all languages toggle, empty state,
/// and system voice tip cleanly across narrow and wide viewports.
void main() {
  const sampleVoices = [
    ReadAloudVoiceItem(
      id: 'samantha',
      name: 'Samantha (Enhanced)',
      locale: 'en-US',
      detail: 'Enhanced',
    ),
    ReadAloudVoiceItem(id: 'daniel', name: 'Daniel', locale: 'en-GB'),
  ];

  Widget sheet({
    List<ReadAloudVoiceItem> voices = sampleVoices,
    String? selectedVoiceId = 'samantha',
    String? samplingVoiceId,
    bool showAllLanguages = false,
    ValueChanged<String>? onSelectVoice,
    ValueChanged<String>? onPlaySample,
    ValueChanged<bool>? onShowAllLanguagesChanged,
    VoidCallback? onClose,
    String? emptyMessage,
    String? systemVoiceTip =
        'More voices are available free in your device settings.',
  }) => Align(
    alignment: Alignment.bottomCenter,
    child: QuarkBookReadAloudVoiceSheet(
      voices: voices,
      selectedVoiceId: selectedVoiceId,
      samplingVoiceId: samplingVoiceId,
      showAllLanguages: showAllLanguages,
      onSelectVoice: onSelectVoice ?? (_) {},
      onPlaySample: onPlaySample,
      onShowAllLanguagesChanged: onShowAllLanguagesChanged,
      onClose: onClose ?? () {},
      emptyMessage: emptyMessage,
      systemVoiceTip: systemVoiceTip,
    ),
  );

  testBothViewports('lays out cleanly with voices and system tip', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      sheet(onPlaySample: (_) {}, onShowAllLanguagesChanged: (_) {}),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('book_read_aloud_voice_sheet')),
      findsOneWidget,
    );
    expect(find.text('Samantha (Enhanced)'), findsOneWidget);
    expect(find.text('Daniel'), findsOneWidget);
  });

  testWidgets('fires select, sample, toggle, and close callbacks', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      sheet(
        onSelectVoice: (id) => events.add('select:$id'),
        onPlaySample: (id) => events.add('sample:$id'),
        onShowAllLanguagesChanged: (v) => events.add('all:$v'),
        onClose: () => events.add('close'),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('book_read_aloud_voice_row_daniel')),
    );
    await tester.tap(
      find.byKey(const ValueKey('book_read_aloud_voice_sample_samantha')),
    );
    await tester.tap(
      find.byKey(const ValueKey('book_read_aloud_voice_show_all')),
    );
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_voice_close')));
    await tester.pump();

    expect(events, ['select:daniel', 'sample:samantha', 'all:true', 'close']);
  });

  testWidgets('renders empty state when no offline voices are available', (
    tester,
  ) async {
    await pumpAt(
      tester,
      sheet(
        voices: const [],
        emptyMessage: 'No offline voice is installed on this phone.',
      ),
    );
    expect(
      find.text('No offline voice is installed on this phone.'),
      findsOneWidget,
    );
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from tokens', (tester) async {
      await pumpAt(tester, sheet(onPlaySample: (_) {}), brightness: brightness);
      final material = tester.widget<Material>(
        find.byKey(const ValueKey('book_read_aloud_voice_sheet')),
      );
      expect(material.color, tokens.card);
    });
  }

  testBothViewports('meets tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      sheet(onPlaySample: (_) {}, onShowAllLanguagesChanged: (_) {}),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together at large text scales', (tester, size) async {
    await pumpAt(
      tester,
      sheet(onPlaySample: (_) {}, onShowAllLanguagesChanged: (_) {}),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
