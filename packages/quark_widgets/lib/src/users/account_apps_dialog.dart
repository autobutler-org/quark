import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/account_apps_selection.dart';
import '../models/grantable_app.dart';
import '../theme/quark_tokens.dart';
import 'account_apps_picker.dart';
import 'landing_app_picker.dart';

/// Asks which apps an account can open (#4118) and optionally which granted
/// app it opens on by default (#4120): used when approving a pending request,
/// when editing an existing account's granted apps, and, with
/// [showLandingApp] false, when changing the Quark's default apps (#5132).
///
/// It does not close itself. [onSubmit] receives an [AccountAppsSelection] and
/// [onCancel] fires on the cancel button; the caller pops the dialog once the
/// Quark accepts the change. While that request is out the caller passes
/// [isSubmitting], and a refusal comes back in as [error], so the dialog stays
/// open with the switches as the admin left them.
///
/// Key prefixes, where `<prefix>` is [keyPrefix]:
/// `<prefix>_explanation`, `<prefix>_<appId>`, `<prefix>_landing_app`,
/// `<prefix>_cancel`, and `<prefix>_submit`.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => AccountAppsDialog(
///     title: 'Apps for bob',
///     submitLabel: 'Save',
///     initialApps: currentApps,
///     initialLandingApp: currentLandingApp,
///     onSubmit: save,
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class AccountAppsDialog extends StatefulWidget {
  /// Creates the app-selection dialog titled [title].
  const AccountAppsDialog({
    required this.title,
    required this.submitLabel,
    required this.onSubmit,
    required this.onCancel,
    this.initialApps = GrantableApp.all,
    this.availableApps = GrantableApp.all,
    this.initialLandingApp,
    this.isSubmitting = false,
    this.error,
    this.keyPrefix = 'account_apps',
    this.showLandingApp = true,
    super.key,
  });

  /// Dialog heading, such as "Approve dee" or "Apps for bob".
  final String title;

  /// Label for the primary action button, such as "Approve" or "Save".
  final String submitLabel;

  /// Called with the selected apps and opening-app choice when submitted.
  final ValueChanged<AccountAppsSelection> onSubmit;

  /// Called when the admin dismisses the dialog through its cancel button.
  final VoidCallback onCancel;

  /// Apps turned on when the dialog opens. Defaults to every grantable app.
  final Set<GrantableApp> initialApps;

  /// Apps the Quark can grant, which the picker offers. Defaults to every app.
  final Set<GrantableApp> availableApps;

  /// Opening app stored when the dialog opens, or null for automatic.
  final GrantableApp? initialLandingApp;

  /// Whether a save or approval is in flight. Disables all switches,
  /// dropdown, and buttons.
  final bool isSubmitting;

  /// A sentence saying why the last attempt was refused, composed by the
  /// caller. Shown above the buttons.
  final String? error;

  /// Key prefix shared by the picker and action buttons.
  final String keyPrefix;

  /// Whether to ask which app the account opens on. False leaves the
  /// opening-app picker out, for a set of apps that is not one account's.
  final bool showLandingApp;

  @override
  State<AccountAppsDialog> createState() => _AccountAppsDialogState();
}

class _AccountAppsDialogState extends State<AccountAppsDialog> {
  late Set<GrantableApp> _apps = Set.of(widget.initialApps);
  late GrantableApp? _landingApp =
      widget.initialLandingApp != null &&
          widget.initialApps.contains(widget.initialLandingApp)
      ? widget.initialLandingApp
      : null;
  bool _landingAppChanged = false;

  String? _landingHelperText() {
    final saved = widget.initialLandingApp;
    if (!_landingAppChanged && saved != null && !_apps.contains(saved)) {
      return 'Saved choice (${saved.label}) stays if re-enabled.';
    }
    if (_apps.isEmpty) {
      return 'Opens Settings when no apps are enabled.';
    }
    if (_landingApp == null) {
      return 'Automatic opens ${LandingAppPicker.automaticAppFor(_apps)!.label}.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final prefix = widget.keyPrefix;

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AccountAppsPicker(
                availableApps: widget.availableApps,
                selected: _apps,
                keyPrefix: prefix,
                onChanged: widget.isSubmitting
                    ? null
                    : (apps) => setState(() {
                        _apps = apps;
                        if (_landingApp != null &&
                            !apps.contains(_landingApp)) {
                          _landingApp = null;
                        } else if (!_landingAppChanged &&
                            _landingApp == null &&
                            widget.initialLandingApp != null &&
                            apps.contains(widget.initialLandingApp)) {
                          _landingApp = widget.initialLandingApp;
                        }
                      }),
              ),
              if (widget.showLandingApp) ...[
                SizedBox(height: tokens.spacingMd),
                LandingAppPicker(
                  availableApps: _apps,
                  selected: _landingApp,
                  labelText: 'Opens on',
                  fieldKey: ValueKey('${prefix}_landing_app'),
                  helperText: _landingHelperText(),
                  onChanged: widget.isSubmitting
                      ? null
                      : (app) => setState(() {
                          _landingApp = app;
                          _landingAppChanged = true;
                        }),
                ),
              ],
              if (error != null) ...[
                SizedBox(height: tokens.spacingSm),
                Text(error, style: TextStyle(color: tokens.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: ValueKey('${prefix}_cancel'),
          onPressed: widget.isSubmitting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: ValueKey('${prefix}_submit'),
          onPressed: widget.isSubmitting
              ? null
              : () => widget.onSubmit(
                  AccountAppsSelection(
                    apps: Set.unmodifiable(_apps),
                    landingApp: _landingApp,
                    landingAppChanged: _landingAppChanged,
                  ),
                ),
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : Text(widget.submitLabel),
        ),
      ],
    );
  }
}
