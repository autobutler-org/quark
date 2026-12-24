import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/vault_autofill_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings control that shows whether Quark is Android's current password
/// autofill service and opens Android's autofill service chooser (#3600).
///
/// Renders nothing on web, desktop, iOS, and Android API 24–25 where the
/// `AutofillService` is not enabled. Refreshes its status automatically when
/// the app resumes after the user returns from system Settings.
///
/// Key: `settings_vault_autofill_toggle` on the toggle row.
class VaultAutofillSetting extends StatefulWidget {
  /// Creates the password autofill setting. Tests pass a fake [settings].
  const VaultAutofillSetting({this.settings, super.key});

  /// Whether the current target platform can host Android autofill settings.
  static bool get isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Platform bridge queried for support and status, and used to launch
  /// Android's autofill chooser. Defaults to [vaultAutofillSettings].
  final VaultAutofillSettings? settings;

  @override
  State<VaultAutofillSetting> createState() => _VaultAutofillSettingState();
}

class _VaultAutofillSettingState extends State<VaultAutofillSetting>
    with WidgetsBindingObserver {
  VaultAutofillSettings get _settings =>
      widget.settings ?? vaultAutofillSettings;

  bool _supported = false;
  bool _enabled = false;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    final supported = await _settings.isSupported();
    final enabled = supported ? await _settings.isEnabled() : false;
    if (!mounted) return;
    if (supported != _supported || enabled != _enabled) {
      setState(() {
        _supported = supported;
        _enabled = enabled;
      });
    }
  }

  Future<void> _openSettings() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final launched = await _settings.openSettings();
      if (!mounted) return;
      if (!launched) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Open your device Settings and choose Quark as your autofill '
              'service.',
            ),
          ),
        );
      }
      await _refresh();
    } finally {
      if (mounted) {
        setState(() => _opening = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_supported) return const SizedBox.shrink();
    return QuarkSection(
      title: 'Password autofill',
      child: SettingsRow.toggle(
        key: const ValueKey('settings_vault_autofill_toggle'),
        title: const Text('Autofill passwords'),
        subtitle: Text(
          _enabled
              ? 'Quark is your autofill service on this device.'
              : 'Use Quark to fill saved logins in other apps and browsers. '
                    'Turn on face or fingerprint unlock in Vault so Quark can '
                    'unlock logins.',
        ),
        value: _enabled,
        onChanged: _opening ? null : (_) => unawaited(_openSettings()),
      ),
    );
  }
}
