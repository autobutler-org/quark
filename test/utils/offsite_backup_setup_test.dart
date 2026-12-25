// cspell:ignore cloudflarestorage
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/utils/offsite_backup_setup.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #5387: the setup form's values to and from what the Quark speaks.
void main() {
  const saved = OffsiteBackupStatus(
    configured: true,
    state: OffsiteCopyState.current,
    provider: 'cloudflare-r2',
    endpoint: 'https://acct.r2.cloudflarestorage.com',
    bucket: 'family',
    schedule: 'weekly',
    speed: 'gentle',
    hasRecoveryKey: true,
  );

  test('an empty form for a Quark with no off-site copy', () {
    expect(offsiteSetupValues(null), const OffsiteBackupSetupValues());
    expect(
      offsiteSetupValues(
        const OffsiteBackupStatus(
          configured: false,
          state: OffsiteCopyState.notSetUp,
        ),
      ),
      const OffsiteBackupSetupValues(),
    );
  });

  test('the saved bucket and schedule, never the keys', () {
    expect(
      offsiteSetupValues(saved),
      const OffsiteBackupSetupValues(
        provider: OffsiteBackupProvider.cloudflareR2,
        endpoint: 'acct.r2.cloudflarestorage.com',
        bucket: 'family',
        schedule: OffsiteBackupSchedule.weekly,
        speed: OffsiteBackupSpeed.gentle,
      ),
    );
  });

  test('every provider, schedule and speed maps to the Quark\'s name', () {
    const wire = {
      OffsiteBackupProvider.backblazeB2: 'backblaze-b2',
      OffsiteBackupProvider.cloudflareR2: 'cloudflare-r2',
      OffsiteBackupProvider.other: 's3',
    };
    for (final provider in OffsiteBackupProvider.values) {
      final settings = offsiteSettings(
        OffsiteBackupSetupValues(
          provider: provider,
          endpoint: 'e',
          bucket: 'b',
          keyId: 'id',
          key: 'secret',
          schedule: OffsiteBackupSchedule.daily,
          speed: OffsiteBackupSpeed.unlimited,
        ),
        recoveryKey: const ['able', 'about'],
      );
      expect(settings.provider, wire[provider]);
      expect(settings.schedule, 'daily');
      expect(settings.speed, 'unlimited');
      expect(settings.accessKeyId, 'id');
      expect(settings.secretAccessKey, 'secret');
      expect(settings.recoveryKey, 'able about');
    }
  });

  test('a new key is needed for a first setup or another bucket only', () {
    final same = offsiteSetupValues(saved);

    expect(offsiteNeedsRecoveryKey(null, same), isTrue);
    expect(offsiteNeedsRecoveryKey(saved, same), isFalse);
    expect(
      offsiteNeedsRecoveryKey(
        saved,
        const OffsiteBackupSetupValues(
          endpoint: 'acct.r2.cloudflarestorage.com',
          bucket: 'other',
        ),
      ),
      isTrue,
    );
    expect(
      offsiteNeedsRecoveryKey(
        const OffsiteBackupStatus(
          configured: true,
          state: OffsiteCopyState.waiting,
          endpoint: 'https://acct.r2.cloudflarestorage.com',
          bucket: 'family',
        ),
        same,
      ),
      isTrue,
    );
  });
}
