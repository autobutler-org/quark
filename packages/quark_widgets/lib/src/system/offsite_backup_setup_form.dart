// cspell:ignore backblazeb youraccount cloudflarestorage
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/offsite_backup_setup_values.dart';
import '../theme/quark_tokens.dart';
import 'offsite_backup_setup_form/offsite_backup_choice_list.dart';

/// The form that says where the Quark's off-site copy goes and when: a storage
/// provider, the bucket and its two keys, a schedule and an upload speed, each
/// with a plain line saying what it means and the provider's steps written out.
///
/// It starts from [initial] and calls [onSubmit] with what was entered. It
/// talks to no one: the caller checks the bucket and renders what went wrong
/// as [error]. With [keepsStoredKeys] the two key fields may stay empty, which
/// keeps the keys already saved for an unchanged bucket. Continue is disabled
/// until the address, the bucket and the keys are filled in, and while
/// [isSubmitting].
///
/// Key prefixes: `offsite_setup_provider_<name>`, `offsite_setup_schedule_<name>`
/// and `offsite_setup_speed_<name>` on the choices, `offsite_setup_steps` on
/// the provider's steps, `offsite_setup_endpoint`, `offsite_setup_bucket`,
/// `offsite_setup_key_id` and `offsite_setup_key` on the fields,
/// `offsite_setup_error` on the error line, and `offsite_setup_cancel` and
/// `offsite_setup_submit` on the buttons.
///
/// ```dart
/// OffsiteBackupSetupForm(
///   initial: const OffsiteBackupSetupValues(),
///   error: controller.error,
///   isSubmitting: controller.isChecking,
///   onSubmit: controller.useBucket,
///   onCancel: close,
/// )
/// ```
class OffsiteBackupSetupForm extends StatefulWidget {
  /// Creates the form, filled in from [initial].
  const OffsiteBackupSetupForm({
    required this.onSubmit,
    this.initial = const OffsiteBackupSetupValues(),
    this.keepsStoredKeys = false,
    this.isSubmitting = false,
    this.error,
    this.onCancel,
    super.key,
  });

  /// What the form starts with: empty for a first setup, the saved bucket and
  /// schedule when changing one. The keys are never filled in.
  final OffsiteBackupSetupValues initial;

  /// Whether the Quark already has keys for [initial]'s bucket, so both key
  /// fields may be left empty to keep them.
  final bool keepsStoredKeys;

  /// Whether the caller is working on a submit. Disables the form.
  final bool isSubmitting;

  /// What went wrong, in the caller's words. Null draws no line.
  final String? error;

  /// Called with the entered values when Continue is tapped.
  final ValueChanged<OffsiteBackupSetupValues> onSubmit;

  /// Called when Cancel is tapped. Null draws no Cancel button.
  final VoidCallback? onCancel;

  @override
  State<OffsiteBackupSetupForm> createState() => _OffsiteBackupSetupFormState();
}

class _OffsiteBackupSetupFormState extends State<OffsiteBackupSetupForm> {
  static const _providerTitles = {
    OffsiteBackupProvider.backblazeB2: 'Backblaze B2',
    OffsiteBackupProvider.cloudflareR2: 'Cloudflare R2',
    OffsiteBackupProvider.other: 'Another provider',
  };
  static const _providerDetails = {
    OffsiteBackupProvider.backblazeB2: 'A common, low-cost choice.',
    OffsiteBackupProvider.cloudflareR2: 'No fee to download your copy.',
    OffsiteBackupProvider.other: 'Any storage that works with "S3".',
  };
  static const _steps = {
    OffsiteBackupProvider.backblazeB2: [
      'Sign in at backblaze.com and create a private bucket.',
      'Create an application key that can only use that bucket.',
      'Copy the bucket\'s Endpoint, the keyID and the applicationKey into '
          'the boxes below.',
    ],
    OffsiteBackupProvider.cloudflareR2: [
      'Sign in at cloudflare.com, open R2 and create a bucket.',
      'Create an API token for that bucket that can read and write.',
      'Copy the S3 address, the Access Key ID and the Secret Access Key '
          'into the boxes below.',
    ],
    OffsiteBackupProvider.other: [
      'Create a private bucket with your provider.',
      'Create a key that can only use that bucket.',
      'Do not choose "cold" or "archive" storage: Quark has to read the '
          'copy to check it.',
    ],
  };
  static const _endpointHints = {
    OffsiteBackupProvider.backblazeB2: 's3.us-west-004.backblazeb2.com',
    OffsiteBackupProvider.cloudflareR2: 'youraccount.r2.cloudflarestorage.com',
    OffsiteBackupProvider.other: 's3.example.com',
  };
  static const _scheduleTitles = {
    OffsiteBackupSchedule.overnight: 'Every night (recommended)',
    OffsiteBackupSchedule.daily: 'Once a day, at any time',
    OffsiteBackupSchedule.weekly: 'Once a week',
  };
  static const _scheduleDetails = {
    OffsiteBackupSchedule.overnight:
        'Between 1 and 6 in the morning, so your internet is free by day.',
    OffsiteBackupSchedule.daily:
        'Whenever a day has passed since the last copy.',
    OffsiteBackupSchedule.weekly: 'One night a week, between 1 and 6.',
  };
  static const _speedTitles = {
    OffsiteBackupSpeed.gentle: 'Gentle',
    OffsiteBackupSpeed.faster: 'Faster',
    OffsiteBackupSpeed.unlimited: 'No limit',
  };
  static const _speedDetails = {
    OffsiteBackupSpeed.gentle: 'Leaves room for video calls and streaming.',
    OffsiteBackupSpeed.faster: 'Best while everyone is asleep.',
    OffsiteBackupSpeed.unlimited: 'Uses all the upload speed you have.',
  };

  late final _endpoint = TextEditingController(text: widget.initial.endpoint);
  late final _bucket = TextEditingController(text: widget.initial.bucket);
  final _keyId = TextEditingController();
  final _key = TextEditingController();
  late OffsiteBackupProvider _provider = widget.initial.provider;
  late OffsiteBackupSchedule _schedule = widget.initial.schedule;
  late OffsiteBackupSpeed _speed = widget.initial.speed;
  // Until a speed is picked by hand it follows the schedule: gentle for a
  // copy that may run by day, faster for one that runs at night.
  bool _speedPicked = false;

  @override
  void dispose() {
    _endpoint.dispose();
    _bucket.dispose();
    _keyId.dispose();
    _key.dispose();
    super.dispose();
  }

  OffsiteBackupSetupValues get _values => OffsiteBackupSetupValues(
    provider: _provider,
    endpoint: _endpoint.text.trim(),
    bucket: _bucket.text.trim(),
    keyId: _keyId.text.trim(),
    key: _key.text.trim(),
    schedule: _schedule,
    speed: _speed,
  );

  bool get _complete {
    final values = _values;
    if (values.endpoint.isEmpty || values.bucket.isEmpty) return false;
    if (values.keyId.isNotEmpty && values.key.isNotEmpty) return true;
    return widget.keepsStoredKeys &&
        values.keyId.isEmpty &&
        values.key.isEmpty &&
        values.isSameBucketAs(widget.initial);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    final busy = widget.isSubmitting;
    final error = widget.error;
    final onCancel = widget.onCancel;
    final steps = _steps[_provider] ?? const <String>[];
    final refresh = busy ? null : (String _) => setState(() {});

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Quark locks everything before it leaves your home. Your storage '
          'provider only ever holds a locked copy. You pay them directly; '
          'Autobutler charges nothing and never sees your files.',
          style: theme.textTheme.bodyMedium,
        ),
        SizedBox(height: tokens.spacingMd),
        OffsiteBackupChoiceList<OffsiteBackupProvider>(
          heading: 'Where should the copy go?',
          choices: OffsiteBackupProvider.values,
          selected: _provider,
          titles: _providerTitles,
          details: _providerDetails,
          keyPrefix: 'offsite_setup_provider',
          onSelected: busy ? null : (v) => setState(() => _provider = v),
        ),
        DecoratedBox(
          key: const ValueKey('offsite_setup_steps'),
          decoration: BoxDecoration(
            color: tokens.background,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingSm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < steps.length; i++)
                  Padding(
                    padding: EdgeInsets.only(
                      top: i == 0 ? 0 : tokens.spacingXs,
                    ),
                    child: Text(
                      '${i + 1}. ${steps[i]}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.cardForeground,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SizedBox(height: tokens.spacingMd),
        TextField(
          key: const ValueKey('offsite_setup_endpoint'),
          controller: _endpoint,
          enabled: !busy,
          autocorrect: false,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'Storage address',
            hintText: _endpointHints[_provider],
            border: const OutlineInputBorder(),
          ),
          onChanged: refresh,
        ),
        SizedBox(height: tokens.spacingSm),
        TextField(
          key: const ValueKey('offsite_setup_bucket'),
          controller: _bucket,
          enabled: !busy,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Bucket name',
            border: OutlineInputBorder(),
          ),
          onChanged: refresh,
        ),
        SizedBox(height: tokens.spacingSm),
        TextField(
          key: const ValueKey('offsite_setup_key_id'),
          controller: _keyId,
          enabled: !busy,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            labelText: 'Key ID',
            border: OutlineInputBorder(),
          ),
          onChanged: refresh,
        ),
        SizedBox(height: tokens.spacingSm),
        TextField(
          key: const ValueKey('offsite_setup_key'),
          controller: _key,
          enabled: !busy,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            labelText: 'Key',
            border: OutlineInputBorder(),
          ),
          onChanged: refresh,
        ),
        if (widget.keepsStoredKeys) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            'Leave both key boxes empty to keep the keys Quark already has.',
            style: muted,
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        OffsiteBackupChoiceList<OffsiteBackupSchedule>(
          heading: 'When should Quark copy?',
          choices: OffsiteBackupSchedule.values,
          selected: _schedule,
          titles: _scheduleTitles,
          details: _scheduleDetails,
          keyPrefix: 'offsite_setup_schedule',
          onSelected: busy
              ? null
              : (v) => setState(() {
                  _schedule = v;
                  if (!_speedPicked) {
                    _speed = v == OffsiteBackupSchedule.daily
                        ? OffsiteBackupSpeed.gentle
                        : OffsiteBackupSpeed.faster;
                  }
                }),
        ),
        SizedBox(height: tokens.spacingSm),
        OffsiteBackupChoiceList<OffsiteBackupSpeed>(
          heading: 'How much of your internet may it use?',
          choices: OffsiteBackupSpeed.values,
          selected: _speed,
          titles: _speedTitles,
          details: _speedDetails,
          keyPrefix: 'offsite_setup_speed',
          onSelected: busy
              ? null
              : (v) => setState(() {
                  _speed = v;
                  _speedPicked = true;
                }),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          'The first copy sends everything and can take days or weeks on a '
          'home connection. After that, only what changed is sent.',
          style: muted,
        ),
        if (error != null) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            error,
            key: const ValueKey('offsite_setup_error'),
            style: theme.textTheme.bodyMedium?.copyWith(color: tokens.error),
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          children: [
            if (busy) const QuarkLoader(size: 20),
            if (onCancel != null)
              TextButton(
                key: const ValueKey('offsite_setup_cancel'),
                onPressed: busy ? null : onCancel,
                child: const Text('Cancel'),
              ),
            FilledButton(
              key: const ValueKey('offsite_setup_submit'),
              onPressed: busy || !_complete
                  ? null
                  : () => widget.onSubmit(_values),
              child: const Text('Continue'),
            ),
          ],
        ),
      ],
    );
  }
}
