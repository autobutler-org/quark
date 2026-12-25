// cspell:ignore backblazeb
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The off-site setup form: what it submits, when Continue is enabled, and
/// that it fits both viewports.
void main() {
  const submit = ValueKey('offsite_setup_submit');

  Future<void> pump(
    WidgetTester tester, {
    Size size = wideViewport,
    OffsiteBackupSetupValues initial = const OffsiteBackupSetupValues(),
    bool keepsStoredKeys = false,
    bool isSubmitting = false,
    String? error,
    ValueChanged<OffsiteBackupSetupValues>? onSubmit,
    VoidCallback? onCancel,
  }) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: OffsiteBackupSetupForm(
          initial: initial,
          keepsStoredKeys: keepsStoredKeys,
          isSubmitting: isSubmitting,
          error: error,
          onSubmit: onSubmit ?? (_) {},
          onCancel: onCancel,
        ),
      ),
      size: size,
    );
    // The loader of a busy step never settles.
    if (!isSubmitting) await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester) =>
      tester.widget<FilledButton>(find.byKey(submit)).onPressed != null;

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testBothViewports('fits with an error and every choice', (
    tester,
    size,
  ) async {
    await pump(
      tester,
      size: size,
      keepsStoredKeys: true,
      error:
          'Your storage provider did not accept those keys. Check the key '
          'ID and the key and try again.',
      onCancel: () {},
    );

    for (final provider in OffsiteBackupProvider.values) {
      expect(
        find.byKey(ValueKey('offsite_setup_provider_${provider.name}')),
        findsOneWidget,
      );
    }
    for (final schedule in OffsiteBackupSchedule.values) {
      expect(
        find.byKey(ValueKey('offsite_setup_schedule_${schedule.name}')),
        findsOneWidget,
      );
    }
    for (final speed in OffsiteBackupSpeed.values) {
      expect(
        find.byKey(ValueKey('offsite_setup_speed_${speed.name}')),
        findsOneWidget,
      );
    }
    expect(find.byKey(const ValueKey('offsite_setup_error')), findsOneWidget);
    expect(find.byKey(const ValueKey('offsite_setup_cancel')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Continue waits for the address, bucket and both keys', (
    tester,
  ) async {
    OffsiteBackupSetupValues? submitted;
    await pump(tester, onSubmit: (values) => submitted = values);
    expect(enabled(tester), isFalse);

    await tester.enterText(
      find.byKey(const ValueKey('offsite_setup_endpoint')),
      ' s3.us-west-004.backblazeb2.com ',
    );
    await tester.enterText(
      find.byKey(const ValueKey('offsite_setup_bucket')),
      'family-backup',
    );
    await tester.enterText(
      find.byKey(const ValueKey('offsite_setup_key_id')),
      'key-id',
    );
    await tester.pump();
    expect(enabled(tester), isFalse);

    await tester.enterText(
      find.byKey(const ValueKey('offsite_setup_key')),
      'key-secret',
    );
    await tester.pump();
    expect(enabled(tester), isTrue);

    await tapKey(tester, 'offsite_setup_submit');
    expect(
      submitted,
      const OffsiteBackupSetupValues(
        endpoint: 's3.us-west-004.backblazeb2.com',
        bucket: 'family-backup',
        keyId: 'key-id',
        key: 'key-secret',
      ),
    );
  });

  testWidgets('hides the key as it is typed', (tester) async {
    await pump(tester);

    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('offsite_setup_key')),
    );
    expect(field.obscureText, isTrue);
  });

  testWidgets('the speed follows the schedule until one is picked', (
    tester,
  ) async {
    OffsiteBackupSetupValues? submitted;
    await pump(
      tester,
      initial: const OffsiteBackupSetupValues(
        endpoint: 's3.example.com',
        bucket: 'b',
      ),
      keepsStoredKeys: true,
      onSubmit: (values) => submitted = values,
    );

    await tapKey(tester, 'offsite_setup_schedule_daily');
    await tapKey(tester, 'offsite_setup_submit');
    expect(submitted?.schedule, OffsiteBackupSchedule.daily);
    expect(submitted?.speed, OffsiteBackupSpeed.gentle);

    await tapKey(tester, 'offsite_setup_speed_unlimited');
    await tapKey(tester, 'offsite_setup_schedule_weekly');
    await tapKey(tester, 'offsite_setup_submit');
    expect(submitted?.schedule, OffsiteBackupSchedule.weekly);
    expect(submitted?.speed, OffsiteBackupSpeed.unlimited);
  });

  testWidgets('stored keys are kept only for the same bucket', (tester) async {
    await pump(
      tester,
      initial: const OffsiteBackupSetupValues(
        endpoint: 's3.example.com',
        bucket: 'old',
      ),
      keepsStoredKeys: true,
    );
    expect(enabled(tester), isTrue);

    await tester.enterText(
      find.byKey(const ValueKey('offsite_setup_bucket')),
      'new',
    );
    await tester.pump();
    expect(enabled(tester), isFalse);
  });

  testWidgets('shows the steps of the chosen provider', (tester) async {
    await pump(tester);
    expect(find.textContaining('backblaze.com'), findsOneWidget);

    await tapKey(tester, 'offsite_setup_provider_cloudflareR2');
    expect(find.textContaining('backblaze.com'), findsNothing);
    expect(find.textContaining('cloudflare.com'), findsOneWidget);
  });

  testWidgets('is disabled while submitting, and Cancel calls back', (
    tester,
  ) async {
    var canceled = 0;
    await pump(tester, onCancel: () => canceled++);
    await tapKey(tester, 'offsite_setup_cancel');
    expect(canceled, 1);

    await pump(
      tester,
      initial: const OffsiteBackupSetupValues(
        endpoint: 's3.example.com',
        bucket: 'b',
      ),
      keepsStoredKeys: true,
      isSubmitting: true,
      onCancel: () => canceled++,
    );
    expect(enabled(tester), isFalse);
  });
}
