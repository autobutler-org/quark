import 'package:flutter/foundation.dart';

/// The storage providers the off-site backup form offers. They differ only in
/// the steps and the example address the form shows.
enum OffsiteBackupProvider {
  /// Backblaze B2.
  backblazeB2,

  /// Cloudflare R2.
  cloudflareR2,

  /// Any other storage that speaks the S3 standard.
  other,
}

/// When the Quark copies to the off-site bucket.
enum OffsiteBackupSchedule {
  /// Every night, between 1 and 6 in the morning.
  overnight,

  /// Once a day, at any time.
  daily,

  /// One night a week.
  weekly,
}

/// How much of the home's upload speed a copy may use.
enum OffsiteBackupSpeed {
  /// Leaves room for video calls.
  gentle,

  /// Finishes sooner; best overnight.
  faster,

  /// No limit.
  unlimited,
}

/// What a person entered in `OffsiteBackupSetupForm`.
@immutable
class OffsiteBackupSetupValues {
  /// Creates the values. The defaults are an empty form: Backblaze B2, every
  /// night, at the faster speed.
  const OffsiteBackupSetupValues({
    this.provider = OffsiteBackupProvider.backblazeB2,
    this.endpoint = '',
    this.bucket = '',
    this.keyId = '',
    this.key = '',
    this.schedule = OffsiteBackupSchedule.overnight,
    this.speed = OffsiteBackupSpeed.faster,
  });

  /// The storage provider.
  final OffsiteBackupProvider provider;

  /// The provider's storage address, as typed.
  final String endpoint;

  /// The bucket's name.
  final String bucket;

  /// The key ID that signs in to the bucket. Empty with an empty [key] keeps
  /// the keys the Quark already has.
  final String keyId;

  /// The key that goes with [keyId].
  final String key;

  /// When the Quark copies.
  final OffsiteBackupSchedule schedule;

  /// How fast it may upload.
  final OffsiteBackupSpeed speed;

  /// Whether [other] names a different bucket than this.
  bool isSameBucketAs(OffsiteBackupSetupValues other) =>
      endpoint.trim() == other.endpoint.trim() &&
      bucket.trim() == other.bucket.trim();

  @override
  bool operator ==(Object other) =>
      other is OffsiteBackupSetupValues &&
      other.provider == provider &&
      other.endpoint == endpoint &&
      other.bucket == bucket &&
      other.keyId == keyId &&
      other.key == key &&
      other.schedule == schedule &&
      other.speed == speed;

  @override
  int get hashCode =>
      Object.hash(provider, endpoint, bucket, keyId, key, schedule, speed);
}
