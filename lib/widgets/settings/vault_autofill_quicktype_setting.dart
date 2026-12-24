import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/vault_autofill_quicktype_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings control for opt-in iOS QuickType vault login suggestions (#3599).
///
/// Off by default. Uses plain words for older, non-technical users and clearly
/// states that iOS stores site addresses and usernames unencrypted on this
/// phone while passwords stay locked until confirmed. Renders nothing off iOS.
///
/// Refreshes iOS AutoFill provider state automatically when the app resumes
/// after the user visits iPhone Settings.
///
/// Keys:
/// - `settings_vault_autofill_quicktype_toggle` on the toggle row.
/// - `settings_vault_autofill_quicktype_error` on the inline error line.
class VaultAutofillQuickTypeSetting extends StatefulWidget {
  /// Creates the iOS keyboard login suggestions setting. Tests pass a custom
  /// [controller].
  const VaultAutofillQuickTypeSetting({this.controller, super.key});

  /// Whether the current target platform can host iOS QuickType suggestions.
  static bool get isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Controller backing the opt-in toggle. Defaults to
  /// [VaultAutofillQuickTypeController.instance].
  final VaultAutofillQuickTypeController? controller;

  /// Plain-language title shown on the switch row.
  static const String toggleTitle = 'Show my logins above the keyboard';

  /// Plain-language explanation of what turning the switch on stores on this
  /// phone and what stays locked.
  static const String toggleExplanation =
      'Quark lists the sites and usernames on this phone so you can tap one; '
      'passwords stay locked until you confirm. To do this, iOS stores site '
      'addresses and usernames unencrypted on this phone.';

  /// Calm follow-up shown when the switch is on, but Quark is not yet turned
  /// on as an AutoFill provider in iPhone Settings.
  static const String enableInPhoneSettingsHint =
      "To finish, turn on Quark in your phone's Settings under AutoFill & "
      'Passwords.';

  /// Calm follow-up shown when the switch is on, but the vault has not been
  /// unlocked yet in this session to build the list.
  static const String unlockVaultHint =
      'Open Vault and unlock it once so your saved logins can appear.';

  @override
  State<VaultAutofillQuickTypeSetting> createState() =>
      _VaultAutofillQuickTypeSettingState();
}

class _VaultAutofillQuickTypeSettingState
    extends State<VaultAutofillQuickTypeSetting>
    with WidgetsBindingObserver {
  VaultAutofillQuickTypeController get _controller =>
      widget.controller ?? VaultAutofillQuickTypeController.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_controller.refreshProviderState());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_controller.refreshProviderState());
    }
  }

  String _subtitleFor(VaultAutofillQuickTypeController controller) {
    if (!controller.enabled) {
      return VaultAutofillQuickTypeSetting.toggleExplanation;
    }
    if (controller.providerEnabled == false) {
      return '${VaultAutofillQuickTypeSetting.toggleExplanation} '
          '${VaultAutofillQuickTypeSetting.enableInPhoneSettingsHint}';
    }
    if (controller.needsVaultUnlock) {
      return '${VaultAutofillQuickTypeSetting.toggleExplanation} '
          '${VaultAutofillQuickTypeSetting.unlockVaultHint}';
    }
    return VaultAutofillQuickTypeSetting.toggleExplanation;
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.isSupported) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final tokens = QuarkTokens.of(context);
        final error = controller.error == null
            ? null
            : Errors.vaultAutofillQuickType(
                controller.error,
                enabling: controller.lastRequestedEnabled,
              );
        return QuarkSection(
          title: 'Password autofill',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsRow.toggle(
                key: const ValueKey('settings_vault_autofill_quicktype_toggle'),
                title: const Text(VaultAutofillQuickTypeSetting.toggleTitle),
                subtitle: Text(_subtitleFor(controller)),
                value: controller.enabled,
                onChanged: controller.isBusy
                    ? null
                    : (next) => unawaited(controller.setEnabled(next)),
              ),
              if (error != null) ...[
                SizedBox(height: tokens.spacingXs),
                Text(
                  error,
                  key: const ValueKey(
                    'settings_vault_autofill_quicktype_error',
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
