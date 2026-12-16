import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/app_log_sink.dart';
import 'package:quark/widgets/settings/help_support_card.dart';
import 'package:quark_widgets/quark_widgets.dart';

class _FakeSink implements AppLogSink {
  _FakeSink(this.contents, {this.persists = true});

  final String contents;

  @override
  final bool persists;

  @override
  void write(String entry) {}

  @override
  Future<String> read() async => contents;
}

void main() {
  const logsButton = ValueKey('help_app_logs');

  late List<String> copied;
  late List<(String, String)> saved;
  String? savedTo;

  Future<void> pumpCard(WidgetTester tester, AppLogSink sink) async {
    copied = [];
    saved = [];
    savedTo = '/saved/quark-app-logs.txt';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HelpSupportCard(
            log: AppLog(sink: sink),
            saveFile: (Uint8List bytes, String name) async {
              saved.add((utf8.decode(bytes), name));
              return savedTo;
            },
          ),
        ),
      ),
    );
  }

  Future<void> openLogs(WidgetTester tester) async {
    await tester.tap(find.byKey(logsButton));
    await tester.pumpAndSettle();
  }

  // An entry an older build wrote before file names were scrubbed.
  const written = 'ERROR Could not open /home/ada/Photos/beach.jpg\n';
  const scrubbed = 'ERROR Could not open [path]\n';

  testWidgets('shows the preview first and saves nothing until asked', (
    tester,
  ) async {
    await pumpCard(tester, _FakeSink(written));
    await openLogs(tester);

    expect(find.byType(AppLogPreviewDialog), findsOneWidget);
    expect(saved, isEmpty);
    expect(copied, isEmpty);

    await tester.tap(find.byKey(const ValueKey('app_log_preview_close')));
    await tester.pumpAndSettle();

    expect(find.byType(AppLogPreviewDialog), findsNothing);
    expect(saved, isEmpty);
    expect(copied, isEmpty);
  });

  testWidgets('saves the scrubbed log to a file', (tester) async {
    await pumpCard(tester, _FakeSink(written));
    await openLogs(tester);

    await tester.tap(find.byKey(const ValueKey('app_log_preview_save')));
    await tester.pumpAndSettle();

    expect(saved, [(scrubbed, 'quark-app-logs.txt')]);
    expect(find.text('App logs saved'), findsOneWidget);
  });

  testWidgets('says nothing when the save is canceled', (tester) async {
    await pumpCard(tester, _FakeSink(written));
    savedTo = null;
    await openLogs(tester);

    await tester.tap(find.byKey(const ValueKey('app_log_preview_save')));
    await tester.pumpAndSettle();

    expect(saved, hasLength(1));
    expect(find.text('App logs saved'), findsNothing);
  });

  testWidgets('copies the scrubbed log', (tester) async {
    await pumpCard(tester, _FakeSink(written));
    await openLogs(tester);

    await tester.tap(find.byKey(const ValueKey('copy_button')));
    await tester.pump();

    expect(copied, [scrubbed]);
  });

  testWidgets('says so when there is nothing logged yet', (tester) async {
    await pumpCard(tester, _FakeSink(''));
    await openLogs(tester);

    expect(find.text('There is nothing in the app logs yet.'), findsOneWidget);
  });

  testWidgets('offers no logs where none are kept', (tester) async {
    await pumpCard(tester, _FakeSink('', persists: false));

    expect(find.byKey(logsButton), findsNothing);
    expect(find.text('Report an issue'), findsOneWidget);
  });
}
