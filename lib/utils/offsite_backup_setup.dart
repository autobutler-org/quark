import 'package:quark/models/offsite_backup.dart';
import 'package:quark_widgets/quark_widgets.dart';

const _providers = {
  OffsiteBackupProvider.backblazeB2: 'backblaze-b2',
  OffsiteBackupProvider.cloudflareR2: 'cloudflare-r2',
  OffsiteBackupProvider.other: 's3',
};

T _named<T extends Enum>(List<T> values, String name, T fallback) =>
    values.where((value) => value.name == name).firstOrNull ?? fallback;

/// What the setup form starts with for [status]: the saved bucket and
/// schedule, or an empty form when nothing is set up. Keys are never read
/// back from the Quark.
OffsiteBackupSetupValues offsiteSetupValues(OffsiteBackupStatus? status) {
  if (status == null || !status.configured) {
    return const OffsiteBackupSetupValues();
  }
  return OffsiteBackupSetupValues(
    provider:
        _providers.entries
            .where((entry) => entry.value == status.provider)
            .firstOrNull
            ?.key ??
        OffsiteBackupProvider.other,
    endpoint: status.endpoint.replaceFirst('https://', ''),
    bucket: status.bucket,
    schedule: _named(
      OffsiteBackupSchedule.values,
      status.schedule,
      OffsiteBackupSchedule.overnight,
    ),
    speed: _named(
      OffsiteBackupSpeed.values,
      status.speed,
      OffsiteBackupSpeed.faster,
    ),
  );
}

/// The request for what the form's [values] say, with [recoveryKey] the new
/// Backup Recovery Key's words or empty to keep the bucket's own.
OffsiteBackupSettings offsiteSettings(
  OffsiteBackupSetupValues values, {
  List<String> recoveryKey = const [],
}) => OffsiteBackupSettings(
  provider: _providers[values.provider] ?? 's3',
  endpoint: values.endpoint,
  bucket: values.bucket,
  schedule: values.schedule.name,
  speed: values.speed.name,
  accessKeyId: values.keyId,
  secretAccessKey: values.key,
  recoveryKey: recoveryKey.join(' '),
);

/// Whether saving [values] over [status] needs a new Backup Recovery Key:
/// the first setup, a different bucket, or a bucket that never got one.
bool offsiteNeedsRecoveryKey(
  OffsiteBackupStatus? status,
  OffsiteBackupSetupValues values,
) =>
    status == null ||
    !status.configured ||
    !status.hasRecoveryKey ||
    !values.isSameBucketAs(offsiteSetupValues(status));
