import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/widgets/jobs/job_finish_announcer.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// [JobFinishAnnouncer] hides the "Show" snack bar action when the target route
/// belongs to an app the account lacks, while keeping non-app routes (#4119).
void main() {
  tearDown(AppSettings.instance.clearApps);

  Future<
    ({
      StreamController<FileEvent> events,
      GlobalKey<ScaffoldMessengerState> messengerKey,
      List<String> navigated,
    })
  >
  pumpAnnouncer(WidgetTester tester) async {
    final events = StreamController<FileEvent>.broadcast();
    final session = ValueNotifier<String?>(null);
    final controller = JobsController(
      listJobs: ({required kinds}) async => const [],
      events: () => events.stream,
      session: () => session,
    )..start();
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    final navigated = <String>[];
    addTearDown(() async {
      controller.dispose();
      session.dispose();
      await events.close();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        scaffoldMessengerKey: messengerKey,
        home: JobFinishAnnouncer(
          controller: controller,
          messengerKey: messengerKey,
          onNavigate: navigated.add,
          child: const Scaffold(body: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (events: events, messengerKey: messengerKey, navigated: navigated);
  }

  Map<String, dynamic> transcodeJob(String status) => {
    'id': 7,
    'name': 'clip.mov',
    'kind': JobKinds.videoTranscode,
    'status': status,
    'params': {'relPath': 'videos/clip.mov', 'serial': 'SN1', 'format': 'mp4'},
  };

  testWidgets('omits Show action for a /files route without files grant', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.photos]);
    final harness = await pumpAnnouncer(tester);

    harness.events.add(
      FileEvent(
        kind: 'job_completed',
        path: 'videos/clip.mov',
        data: transcodeJob('completed'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Converted clip.mov to MP4'), findsOneWidget);
    expect(find.text('Show'), findsNothing);
    expect(harness.navigated, isEmpty);
  });

  testWidgets('keeps Show action for a /files route when files is granted', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.photos, AppId.files]);
    final harness = await pumpAnnouncer(tester);

    harness.events.add(
      FileEvent(
        kind: 'job_completed',
        path: 'videos/clip.mov',
        data: transcodeJob('completed'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Converted clip.mov to MP4'), findsOneWidget);
    expect(find.text('Show'), findsOneWidget);

    await tester.tap(find.text('Show'));
    await tester.pump();
    expect(harness.navigated, ['/files/videos?serial=SN1']);
  });

  testWidgets('keeps View action for /settings/jobs regardless of app grants', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.photos]);
    final harness = await pumpAnnouncer(tester);

    harness.events.add(
      FileEvent(
        kind: 'job_failed',
        path: 'videos/clip.mov',
        data: transcodeJob('failed'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('View'), findsOneWidget);

    await tester.tap(find.text('View'));
    await tester.pump();
    expect(harness.navigated, ['/settings/jobs']);
  });
}
