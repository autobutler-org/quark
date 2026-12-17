import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/custom_domain_verification_status.dart';
import '../../theme/quark_tokens.dart';

/// Subdomain input field with inline validation and Save / Clear / Check DNS
/// controls inside [QuarkCustomDomainCard] (#1558).
///
/// Keys: `custom_domain_input`, `custom_domain_save`, `custom_domain_clear`,
/// and `custom_domain_check_dns`.
class CustomDomainForm extends StatefulWidget {
  /// Creates the custom domain form showing [savedDomain].
  const CustomDomainForm({
    required this.savedDomain,
    this.isSaving = false,
    this.isChecking = false,
    this.onSave,
    this.onClear,
    this.onCheckDns,
    super.key,
  });

  /// The currently persisted custom domain, or empty when unset.
  final String savedDomain;

  /// Whether a save or clear request is in flight.
  final bool isSaving;

  /// Whether a live DNS verification request is in flight.
  final bool isChecking;

  /// Called with the normalized subdomain when Save is pressed.
  final ValueChanged<String>? onSave;

  /// Called when Clear is pressed.
  final VoidCallback? onClear;

  /// Called when Check DNS is pressed.
  final VoidCallback? onCheckDns;

  @override
  State<CustomDomainForm> createState() => CustomDomainFormState();
}

/// The state of [CustomDomainForm]: the subdomain currently being typed.
class CustomDomainFormState extends State<CustomDomainForm> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.savedDomain,
  );

  @override
  void didUpdateWidget(CustomDomainForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.savedDomain != widget.savedDomain) {
      _controller.text = widget.savedDomain;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _isWorking => widget.isSaving || widget.isChecking;

  bool _canSave(String raw) {
    if (_isWorking || widget.onSave == null) return false;
    if (!CustomDomainVerificationStatus.isValidSubdomain(raw)) return false;
    return CustomDomainVerificationStatus.normalize(raw) != widget.savedDomain;
  }

  void _submit() {
    final raw = _controller.text;
    if (!_canSave(raw)) return;
    widget.onSave!(CustomDomainVerificationStatus.normalize(raw));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final configured = widget.savedDomain.isNotEmpty;

    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final raw = _controller.text;
        final trimmed = raw.trim();
        final validationError = trimmed.isEmpty
            ? null
            : CustomDomainVerificationStatus.validateSubdomain(raw);
        final canSave = _canSave(raw);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacingSm,
          children: [
            TextField(
              key: const ValueKey('custom_domain_input'),
              controller: _controller,
              enabled: !_isWorking && widget.onSave != null,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Subdomain',
                hintText: 'home.mydomain.com',
                helperText: validationError == null
                    ? 'Enter a subdomain you own, such as home.mydomain.com'
                    : null,
                helperMaxLines: 2,
                errorText: validationError,
                errorMaxLines: 2,
              ),
            ),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                FilledButton(
                  key: const ValueKey('custom_domain_save'),
                  onPressed: canSave ? _submit : null,
                  child: widget.isSaving
                      ? const QuarkLoader(size: 20)
                      : const Text('Save'),
                ),
                if (configured && widget.onCheckDns != null)
                  OutlinedButton.icon(
                    key: const ValueKey('custom_domain_check_dns'),
                    onPressed: _isWorking ? null : widget.onCheckDns,
                    icon: widget.isChecking
                        ? const QuarkLoader(size: 16)
                        : const Icon(QuarkIcons.refresh, size: 16),
                    label: const Text('Check DNS'),
                  ),
                if (configured && widget.onClear != null)
                  OutlinedButton(
                    key: const ValueKey('custom_domain_clear'),
                    onPressed: _isWorking ? null : widget.onClear,
                    child: const Text('Clear'),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}
