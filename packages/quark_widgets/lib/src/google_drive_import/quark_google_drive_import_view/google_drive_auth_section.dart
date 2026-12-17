import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../layout/quark_section.dart';
import '../../theme/quark_tokens.dart';
import '../google_drive_import_models.dart';

/// OAuth authorization section supporting both operator relay mode (when
/// configured on the Quark) and user-supplied Desktop OAuth clients with
/// PKCE consent URL and pasted loopback redirect URL or authorization code.
class GoogleDriveAuthSection extends StatefulWidget {
  /// Creates the authorization section.
  const GoogleDriveAuthSection({
    required this.relayConfigured,
    required this.isSubmitting,
    required this.authSession,
    required this.hasWritableDrive,
    required this.onStartRelayAuth,
    required this.onStartDesktopAuth,
    required this.onOpenAuthUrl,
    required this.onCompleteRelayImport,
    required this.onCompleteDesktopImport,
    required this.onResetAuth,
    super.key,
  });

  /// Whether the Quark has operator relay environment variables configured.
  final bool relayConfigured;

  /// Whether an OAuth or start-import request is currently in flight.
  final bool isSubmitting;

  /// Active PKCE authorization session awaiting completion, or null.
  final GoogleDriveAuthSession? authSession;

  /// Whether at least one destination drive is available.
  final bool hasWritableDrive;

  /// Starts relay OAuth sign-in on the Quark.
  final VoidCallback onStartRelayAuth;

  /// Starts Desktop client OAuth with `(clientId, clientSecret)`.
  final void Function(String clientId, String clientSecret) onStartDesktopAuth;

  /// Opens Google's consent URL in the user's browser.
  final ValueChanged<String> onOpenAuthUrl;

  /// Completes a relay OAuth session and queues the import.
  final VoidCallback onCompleteRelayImport;

  /// Completes a Desktop OAuth session with the pasted redirect URL or code.
  final ValueChanged<String> onCompleteDesktopImport;

  /// Clears the pending authorization session so the user can restart.
  final VoidCallback onResetAuth;

  @override
  State<GoogleDriveAuthSection> createState() => _GoogleDriveAuthSectionState();
}

class _GoogleDriveAuthSectionState extends State<GoogleDriveAuthSection> {
  final _clientIdController = TextEditingController();
  final _clientSecretController = TextEditingController();
  final _codeController = TextEditingController();
  bool _useDesktopOverride = false;

  @override
  void dispose() {
    _clientIdController.dispose();
    _clientSecretController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final session = widget.authSession;
    final showRelay = widget.relayConfigured && !_useDesktopOverride;

    return QuarkSection(
      key: const ValueKey('gdrive_auth_section'),
      title: 'Authorize Google Drive (read-only)',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (session == null) ...[
            if (showRelay) ...[
              Text(
                'Approve one-time read-only access to My Drive in your browser. '
                'The PKCE verifier stays on your Quark.',
                style: textTheme.bodyMedium?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('gdrive_start_relay_auth'),
                    onPressed: widget.isSubmitting || !widget.hasWritableDrive
                        ? null
                        : widget.onStartRelayAuth,
                    icon: widget.isSubmitting
                        ? const QuarkLoader(size: 18)
                        : const Icon(QuarkIcons.open_in_new),
                    label: const Text('Connect with Google'),
                  ),
                  OutlinedButton(
                    key: const ValueKey('gdrive_switch_to_desktop'),
                    onPressed: widget.isSubmitting
                        ? null
                        : () => setState(() => _useDesktopOverride = true),
                    child: const Text('Use my own OAuth client'),
                  ),
                ],
              ),
            ] else ...[
              Text(
                'Enter your Google Cloud Desktop OAuth client credentials. '
                'Your client secret and PKCE verifier stay on this Quark.',
                style: textTheme.bodyMedium?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              TextField(
                key: const ValueKey('gdrive_client_id_field'),
                controller: _clientIdController,
                enabled: !widget.isSubmitting,
                decoration: const InputDecoration(
                  labelText: 'Desktop OAuth Client ID',
                  hintText: '1234567890-xxxx.apps.googleusercontent.com',
                ),
              ),
              SizedBox(height: tokens.spacingSm),
              TextField(
                key: const ValueKey('gdrive_client_secret_field'),
                controller: _clientSecretController,
                enabled: !widget.isSubmitting,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Client Secret (optional for PKCE)',
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('gdrive_start_desktop_auth'),
                    onPressed: widget.isSubmitting || !widget.hasWritableDrive
                        ? null
                        : () => widget.onStartDesktopAuth(
                            _clientIdController.text.trim(),
                            _clientSecretController.text.trim(),
                          ),
                    icon: widget.isSubmitting
                        ? const QuarkLoader(size: 18)
                        : const Icon(QuarkIcons.open_in_new),
                    label: const Text('Generate Google sign-in link'),
                  ),
                  if (widget.relayConfigured)
                    OutlinedButton(
                      key: const ValueKey('gdrive_switch_to_relay'),
                      onPressed: widget.isSubmitting
                          ? null
                          : () => setState(() => _useDesktopOverride = false),
                      child: const Text('Use relay sign-in'),
                    ),
                ],
              ),
            ],
          ] else ...[
            Text(
              session.isRelay
                  ? 'Step 1: Open Google sign-in in your browser and approve '
                        'read-only access. Step 2: Return here and start the '
                        'import.'
                  : 'Step 1: Open Google sign-in in your browser and approve '
                        'read-only access. Step 2: Copy the loopback redirect '
                        'URL (or authorization code) from your browser address '
                        'bar and paste it below.',
              style: textTheme.bodyMedium?.copyWith(color: tokens.foreground),
            ),
            SizedBox(height: tokens.spacingSm),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                FilledButton.icon(
                  key: const ValueKey('gdrive_open_auth_url'),
                  onPressed: () => widget.onOpenAuthUrl(session.authUrl),
                  icon: const Icon(QuarkIcons.open_in_new),
                  label: const Text('Open Google sign-in'),
                ),
                OutlinedButton(
                  key: const ValueKey('gdrive_reset_auth'),
                  onPressed: widget.isSubmitting ? null : widget.onResetAuth,
                  child: const Text('Start over'),
                ),
              ],
            ),
            SizedBox(height: tokens.spacingMd),
            if (session.isRelay)
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  key: const ValueKey('gdrive_complete_relay_import'),
                  onPressed: widget.isSubmitting
                      ? null
                      : widget.onCompleteRelayImport,
                  icon: widget.isSubmitting
                      ? const QuarkLoader(size: 18)
                      : const Icon(QuarkIcons.download_outlined),
                  label: const Text('Start import'),
                ),
              )
            else ...[
              TextField(
                key: const ValueKey('gdrive_code_field'),
                controller: _codeController,
                enabled: !widget.isSubmitting,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Redirect URL or authorization code',
                  hintText: 'http://127.0.0.1/?state=...&code=...',
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  key: const ValueKey('gdrive_complete_desktop_import'),
                  onPressed: widget.isSubmitting
                      ? null
                      : () => widget.onCompleteDesktopImport(
                          _codeController.text.trim(),
                        ),
                  icon: widget.isSubmitting
                      ? const QuarkLoader(size: 18)
                      : const Icon(QuarkIcons.download_outlined),
                  label: const Text('Start import'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
