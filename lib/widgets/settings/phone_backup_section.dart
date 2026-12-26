import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark/widgets/settings/ask_for_mobile_data_backup.dart';
import 'package:quark/widgets/settings/phone_free_up_dialog.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Phone backup section of Settings (#4162): the switch, the storage
/// device, the phone's name, whether new photos go to the shared library
/// (#4181, only while the account has one), and Wi-Fi only, where backup runs in the
/// background (iOS #4164, Android #4165) Only while charging with a note on
/// when the phone runs it, a row that opens the Phone backup status screen
/// (#4166), and the row that frees up space on the phone (#4168).
///
/// App-coupled: it reads and drives [PhoneBackupController], opens the
/// **Upload to device** sheet, asks once about mobile data with
/// [askForMobileDataBackup] (#5565), and words a failure with [Errors]. Shown on
/// iOS and Android only; the rows under the switch appear once backup is on.
///
/// Keys: `settings_phone_backup_enabled` on the switch,
/// `settings_phone_backup_change_access` on the button that opens the
/// phone's photo picker, `settings_phone_backup_device` on the storage
/// device row, `settings_phone_backup_name` on the name field,
/// `settings_phone_backup_shared_library` on the shared library switch,
/// `settings_phone_backup_wifi_only` on the Wi-Fi switch,
/// `settings_phone_backup_charging_only` on the charging switch,
/// `settings_phone_backup_status` on the row that opens the status screen,
/// and `settings_phone_backup_free_up` on the row that opens
/// [PhoneFreeUpDialog].
///
/// ```dart
/// if (PhoneBackupController.instance.isSupported) const PhoneBackupSection()
/// ```
class PhoneBackupSection extends StatefulWidget {
  /// Creates the section over [controller],
  /// [PhoneBackupController.instance] unless a test passes its own.
  const PhoneBackupSection({
    super.key,
    this.controller,
    this.pickDevice,
    this.freeUpDialog,
  });

  /// The controller the section reads and drives.
  final PhoneBackupController? controller;

  /// Asks which storage device to use. A test passes its own; null opens
  /// the **Upload to device** sheet.
  final PhoneBackupDevicePicker? pickDevice;

  /// Builds the Free up space dialog. A test passes one over fakes; null
  /// opens [PhoneFreeUpDialog] over the real phone and Quark.
  final PhoneFreeUpDialog Function()? freeUpDialog;

  @override
  State<PhoneBackupSection> createState() => PhoneBackupSectionState();
}

/// The state of [PhoneBackupSection]: the name field's text, which follows
/// the controller until the user types.
class PhoneBackupSectionState extends State<PhoneBackupSection> {
  late final PhoneBackupController _controller =
      widget.controller ?? PhoneBackupController.instance;
  final TextEditingController _name = TextEditingController();
  final FocusNode _nameFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller.addListener(_syncName);
    _nameFocus.addListener(_saveNameOnBlur);
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    _controller.removeListener(_syncName);
    _name.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  void _syncName() {
    final name = _controller.settings.phoneName;
    if (!_nameFocus.hasFocus && _name.text != name) _name.text = name;
  }

  void _saveNameOnBlur() {
    if (!_nameFocus.hasFocus) unawaited(_saveName());
  }

  Future<void> _saveName() async {
    await _controller.setPhoneName(_name.text);
    _syncName();
  }

  Future<UploadTarget?> _pick(
    List<UploadTarget> targets,
    UploadTarget initial,
    String? notice,
  ) async {
    final pick = widget.pickDevice;
    if (pick != null) return pick(targets, initial, notice);
    if (!mounted) return null;
    return showDeviceUploadPicker(
      context,
      targets,
      initial: initial,
      notice: notice,
    );
  }

  /// Runs a change that lists the storage devices, and says so when they
  /// cannot be listed.
  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'load your storage devices'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final settings = _controller.settings;
        final access = _controller.photoAccess;
        return QuarkSection(
          title: PhoneBackupText.title,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(PhoneBackupText.description),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('settings_phone_backup_privacy'),
                  onPressed: () => GoRouter.maybeOf(
                    context,
                  )?.push(AppRoutes.privacySection('permissions')),
                  icon: const Icon(QuarkIcons.shield_outlined, size: 18),
                  label: const Text('How Quark uses photo permissions'),
                ),
              ),
              SettingsRow.toggle(
                key: const ValueKey('settings_phone_backup_enabled'),
                title: const Text(PhoneBackupText.enable),
                value: settings.enabled,
                onChanged: (on) => _change(
                  () => _controller.setEnabled(
                    on,
                    pick: _pick,
                    askMobileData: () => askForMobileDataBackup(this.context),
                  ),
                ),
              ),
              if (access == PhoneBackupAccess.denied)
                Text(
                  PhoneBackupText.noAccess,
                  style: TextStyle(color: tokens.error),
                ),
              if (settings.enabled) ...[
                if (access == PhoneBackupAccess.limited) ...[
                  const Text(PhoneBackupText.limitedAccess),
                  SizedBox(height: tokens.spacingSm),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton(
                      key: const ValueKey(
                        'settings_phone_backup_change_access',
                      ),
                      onPressed: _controller.changeAllowedPhotos,
                      child: const Text(PhoneBackupText.changeAccess),
                    ),
                  ),
                ],
                const Divider(height: 1),
                SettingsRow(
                  key: const ValueKey('settings_phone_backup_device'),
                  title: const Text(PhoneBackupText.device),
                  subtitle: Text(
                    _controller.deviceName ??
                        (settings.serial == null
                            ? PhoneBackupText.noDevice
                            : settings.serial!.isEmpty
                            ? PhoneBackupText.builtInStorage
                            : settings.serial!),
                  ),
                  chevron: true,
                  onTap: () =>
                      _change(() => _controller.chooseDevice(pick: _pick)),
                ),
                SizedBox(height: tokens.spacingSm),
                TextField(
                  key: const ValueKey('settings_phone_backup_name'),
                  controller: _name,
                  focusNode: _nameFocus,
                  textInputAction: TextInputAction.done,
                  maxLength: 60,
                  decoration: const InputDecoration(
                    labelText: PhoneBackupText.phoneName,
                    helperText: PhoneBackupText.phoneNameDetail,
                    helperMaxLines: 3,
                    counterText: '',
                  ),
                  onSubmitted: (_) => _saveName(),
                ),
                if (_controller.offersSharedLibrary) ...[
                  SettingsRow.toggle(
                    key: const ValueKey('settings_phone_backup_shared_library'),
                    title: const Text(PhoneBackupText.toSharedLibrary),
                    subtitle: const Text(PhoneBackupText.toSharedLibraryDetail),
                    value: settings.toSharedLibrary,
                    onChanged: _controller.setToSharedLibrary,
                  ),
                  const Divider(height: 1),
                ],
                SettingsRow.toggle(
                  key: const ValueKey('settings_phone_backup_wifi_only'),
                  title: const Text(PhoneBackupText.wifiOnly),
                  subtitle: const Text(PhoneBackupText.wifiOnlyDetail),
                  value: settings.wifiOnly,
                  onChanged: _controller.setWifiOnly,
                ),
                if (_controller.runsInBackground) ...[
                  const Divider(height: 1),
                  SettingsRow.toggle(
                    key: const ValueKey('settings_phone_backup_charging_only'),
                    title: const Text(PhoneBackupText.chargingOnly),
                    subtitle: const Text(PhoneBackupText.chargingOnlyDetail),
                    value: settings.chargingOnly,
                    onChanged: _controller.setChargingOnly,
                  ),
                  Text(
                    defaultTargetPlatform == TargetPlatform.android
                        ? PhoneBackupText.backgroundNoteAndroid
                        : PhoneBackupText.backgroundNote,
                  ),
                ],
                const Divider(height: 1),
                SettingsRow(
                  key: const ValueKey('settings_phone_backup_status'),
                  title: const Text(PhoneBackupText.statusTitle),
                  subtitle: const Text(PhoneBackupText.statusDetail),
                  chevron: true,
                  onTap: () => context.push(AppRoutes.phoneBackup),
                ),
                const Divider(height: 1),
                SettingsRow(
                  key: const ValueKey('settings_phone_backup_free_up'),
                  title: const Text(PhoneBackupText.freeUp),
                  subtitle: const Text(PhoneBackupText.freeUpDetail),
                  chevron: true,
                  onTap: () => QuarkWidget.showDialog<void>(
                    context,
                    builder: (_) =>
                        widget.freeUpDialog?.call() ??
                        const PhoneFreeUpDialog(),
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
