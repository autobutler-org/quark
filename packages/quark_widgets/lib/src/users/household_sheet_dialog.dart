// cspell:ignore EFGH IJKL MNOP
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/household_sheet_fields.dart';
import '../theme/quark_tokens.dart';
import 'household_sheet_dialog/household_sheet_details_summary.dart';
import 'household_sheet_dialog/household_sheet_field_input.dart';
import 'household_sheet_dialog/household_sheet_one_admin_notice.dart';
import 'household_sheet_dialog/household_sheet_secrets_notice.dart';

/// Asks for optional notes before printing the one-page household sheet
/// (#5224).
///
/// The Quark details ([quarkName], [homeAddress], [quarkId],
/// [adminUsernames]) and loading/printing state live in the caller. Any field
/// left blank prints as a line to fill in by hand; nothing typed here is
/// saved. There is deliberately no field for passwords, recovery phrases,
/// vault data, two-factor secrets, one-time sign-in codes, remote access
/// tokens, or backup keys.
///
/// When [hasOnlyOneAdmin] is true, the dialog notes that only one admin can
/// currently look after this Quark and offers [onNameSecondAdult] to return to
/// People and name a second adult.
///
/// It does not close itself or print: [onPrint] fires with the typed
/// [HouseholdSheetFields], and the caller builds the PDF on the device and
/// opens the platform's print dialog. [isPrinting] disables inputs and buttons
/// while it does, and a failure comes back in as [error].
///
/// Key prefixes: `household_sheet_retry`, `household_sheet_details_summary`,
/// `household_sheet_one_admin_notice`, `household_sheet_name_second_adult`,
/// `household_sheet_quark_location`, `household_sheet_backup_drives`,
/// `household_sheet_backup_key`, `household_sheet_recovery_phrase`,
/// `household_sheet_internet_contract`, `household_sheet_internet_box`,
/// `household_sheet_custom_domain`, `household_sheet_connection_service`,
/// `household_sheet_secrets_notice`, `household_sheet_cancel`, and
/// `household_sheet_print`.
///
/// ```dart
/// HouseholdSheetDialog(
///   quarkName: 'Our Quark',
///   homeAddress: 'https://quark.local',
///   quarkId: 'ABCD-EFGH-IJKL-MNOP',
///   adminUsernames: const ['ada'],
///   hasOnlyOneAdmin: true,
///   onNameSecondAdult: nameSecondAdult,
///   onPrint: printSheet,
///   onCancel: () => Navigator.of(context).pop(),
/// )
/// ```
class HouseholdSheetDialog extends StatefulWidget {
  /// Creates the household sheet dialog.
  const HouseholdSheetDialog({
    required this.quarkName,
    required this.homeAddress,
    required this.quarkId,
    required this.adminUsernames,
    required this.onPrint,
    required this.onCancel,
    this.hasOnlyOneAdmin = false,
    this.onNameSecondAdult,
    this.isLoading = false,
    this.loadError,
    this.onRetry,
    this.isPrinting = false,
    this.error,
    this.initialFields = const HouseholdSheetFields(),
    super.key,
  });

  /// What this Quark is called.
  final String quarkName;

  /// Home address on the local network.
  final String homeAddress;

  /// Short Quark ID fingerprint.
  final String quarkId;

  /// Active admin usernames printed on the sheet.
  final List<String> adminUsernames;

  /// Whether the Quark currently has only one active admin.
  final bool hasOnlyOneAdmin;

  /// Called when the admin taps **Name a second adult**.
  final VoidCallback? onNameSecondAdult;

  /// Whether the Quark's connection details are still loading.
  final bool isLoading;

  /// Error message if loading the Quark's details failed, composed by the
  /// caller.
  final String? loadError;

  /// Retries loading the Quark's details after [loadError].
  final VoidCallback? onRetry;

  /// Whether the PDF is being built and handed to the print dialog.
  final bool isPrinting;

  /// Error message if building or printing the PDF failed, composed by the
  /// caller.
  final String? error;

  /// Optional starting text for the form fields.
  final HouseholdSheetFields initialFields;

  /// Called with the optional notes when **Print** is tapped.
  final ValueChanged<HouseholdSheetFields> onPrint;

  /// Called when **Cancel** is tapped.
  final VoidCallback onCancel;

  @override
  State<HouseholdSheetDialog> createState() => _HouseholdSheetDialogState();
}

class _HouseholdSheetDialogState extends State<HouseholdSheetDialog> {
  late final _quarkLocation = TextEditingController(
    text: widget.initialFields.quarkLocation,
  );
  late final _backupDrives = TextEditingController(
    text: widget.initialFields.backupDrivesLocation,
  );
  late final _backupKey = TextEditingController(
    text: widget.initialFields.backupKeyLocation,
  );
  late final _recoveryPhrase = TextEditingController(
    text: widget.initialFields.recoveryPhraseLocation,
  );
  late final _internetContract = TextEditingController(
    text: widget.initialFields.internetContractHolder,
  );
  late final _internetBox = TextEditingController(
    text: widget.initialFields.internetBoxLoginHolder,
  );
  late final _customDomain = TextEditingController(
    text: widget.initialFields.customDomainHolder,
  );
  late final _connectionService = TextEditingController(
    text: widget.initialFields.connectionService,
  );

  @override
  void dispose() {
    _quarkLocation.dispose();
    _backupDrives.dispose();
    _backupKey.dispose();
    _recoveryPhrase.dispose();
    _internetContract.dispose();
    _internetBox.dispose();
    _customDomain.dispose();
    _connectionService.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.isPrinting || widget.isLoading || widget.loadError != null) {
      return;
    }
    widget.onPrint(
      HouseholdSheetFields(
        quarkLocation: _quarkLocation.text,
        backupDrivesLocation: _backupDrives.text,
        backupKeyLocation: _backupKey.text,
        recoveryPhraseLocation: _recoveryPhrase.text,
        internetContractHolder: _internetContract.text,
        internetBoxLoginHolder: _internetBox.text,
        customDomainHolder: _customDomain.text,
        connectionService: _connectionService.text,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final loadError = widget.loadError;
    final error = widget.error;
    final canPrint =
        !widget.isPrinting && !widget.isLoading && loadError == null;

    return AlertDialog(
      title: const Text('Print household sheet'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingSm,
            children: [
              Text(
                "Prints one page to keep with your family's papers, so anyone "
                'at home knows what this Quark is and how to reach it. '
                'Nothing you type here is saved — leave any line blank to '
                'fill it in by hand.',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (widget.hasOnlyOneAdmin)
                HouseholdSheetOneAdminNotice(
                  onNameSecondAdult: widget.onNameSecondAdult,
                  disabled: widget.isPrinting,
                ),
              if (widget.isLoading)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: tokens.spacingMd),
                  child: Column(
                    spacing: tokens.spacingSm,
                    children: [
                      const QuarkLoader(),
                      Text(
                        'Loading your Quark details…',
                        style: TextStyle(color: tokens.secondaryForeground),
                      ),
                    ],
                  ),
                )
              else if (loadError != null) ...[
                Text(loadError, style: TextStyle(color: tokens.error)),
                if (widget.onRetry != null)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton.icon(
                      key: const ValueKey('household_sheet_retry'),
                      onPressed: widget.onRetry,
                      icon: const Icon(QuarkIcons.refresh, size: 16),
                      label: const Text('Retry'),
                    ),
                  ),
              ] else ...[
                HouseholdSheetDetailsSummary(
                  quarkName: widget.quarkName,
                  homeAddress: widget.homeAddress,
                  quarkId: widget.quarkId,
                  adminUsernames: widget.adminUsernames,
                ),
                HouseholdSheetFieldInput(
                  fieldKey: const ValueKey('household_sheet_quark_location'),
                  controller: _quarkLocation,
                  label: 'Where this Quark sits',
                  hint: 'For example, on the shelf in the study',
                  enabled: !widget.isPrinting,
                ),
                HouseholdSheetFieldInput(
                  fieldKey: const ValueKey('household_sheet_backup_drives'),
                  controller: _backupDrives,
                  label: 'Where the backup drives are kept',
                  hint: 'For example, in the fireproof box in the hall closet',
                  enabled: !widget.isPrinting,
                ),
                HouseholdSheetFieldInput(
                  fieldKey: const ValueKey('household_sheet_backup_key'),
                  controller: _backupKey,
                  label: 'Where the Backup Key is kept',
                  hint:
                      'For example, sealed envelope in the desk drawer — '
                      'somewhere other than where the backup drive is kept, '
                      'never the words',
                  enabled: !widget.isPrinting,
                ),
                HouseholdSheetFieldInput(
                  fieldKey: const ValueKey('household_sheet_recovery_phrase'),
                  controller: _recoveryPhrase,
                  label:
                      'Where the sealed recovery phrase is kept, and whose it is',
                  hint: "For example, Pat's sealed envelope in the safe",
                  enabled: !widget.isPrinting,
                ),
                HouseholdSheetFieldInput(
                  fieldKey: const ValueKey('household_sheet_internet_contract'),
                  controller: _internetContract,
                  label: 'Internet contract (whose name it is in)',
                  hint: 'Name on the account — never a password',
                  enabled: !widget.isPrinting,
                ),
                HouseholdSheetFieldInput(
                  fieldKey: const ValueKey('household_sheet_internet_box'),
                  controller: _internetBox,
                  label: 'Internet box login (whose name it is in)',
                  hint: 'Name only — never the password',
                  enabled: !widget.isPrinting,
                ),
                HouseholdSheetFieldInput(
                  fieldKey: const ValueKey('household_sheet_custom_domain'),
                  controller: _customDomain,
                  label: 'Custom domain account (if you have one)',
                  hint: 'Name on the account — never a password',
                  enabled: !widget.isPrinting,
                ),
                HouseholdSheetFieldInput(
                  fieldKey: const ValueKey(
                    'household_sheet_connection_service',
                  ),
                  controller: _connectionService,
                  label:
                      'Away-from-home connection service (if changed from the default)',
                  hint: 'Its name or web address — never a key',
                  enabled: !widget.isPrinting,
                  textInputAction: TextInputAction.done,
                  onSubmitted: _submit,
                ),
                const HouseholdSheetSecretsNotice(),
              ],
              if (error != null)
                Text(error, style: TextStyle(color: tokens.error)),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('household_sheet_cancel'),
          onPressed: widget.isPrinting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('household_sheet_print'),
          onPressed: canPrint ? _submit : null,
          child: widget.isPrinting
              ? const QuarkLoader(size: 20)
              : const Text('Print'),
        ),
      ],
    );
  }
}
