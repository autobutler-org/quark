import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// First entry screen when the invited person opened `/invite` manually
/// without a link query, so they can paste an invitation link or code (#4450).
class InvitationCodeStep extends StatefulWidget {
  /// Creates the code entry step.
  const InvitationCodeStep({
    required this.onSubmit,
    required this.onBackToSignIn,
    this.isSubmitting = false,
    this.error,
    super.key,
  });

  /// Called with the trimmed text the person pasted or typed.
  final ValueChanged<String> onSubmit;

  /// Returns to the sign-in screen.
  final VoidCallback onBackToSignIn;

  /// Whether the invitation is currently being checked.
  final bool isSubmitting;

  /// A plain-language error composed by the caller, or null.
  final String? error;

  @override
  State<InvitationCodeStep> createState() => _InvitationCodeStepState();
}

class _InvitationCodeStepState extends State<InvitationCodeStep> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.isSubmitting) return;
    widget.onSubmit(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          QuarkIcons.person_add_outlined,
          size: 56,
          color: theme.colorScheme.primary,
          semanticLabel: 'Invitation',
        ),
        SizedBox(height: tokens.spacingMd),
        Text(
          "Join your household's Quark",
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
          textAlign: TextAlign.center,
        ),
        SizedBox(height: tokens.spacingSm),
        Text(
          'Paste the invitation link or code that was shared with you.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: tokens.mutedForeground,
          ),
          textAlign: TextAlign.center,
        ),
        SizedBox(height: tokens.spacingLg),
        if (widget.error != null) ...[
          Container(
            padding: EdgeInsets.all(tokens.spacingMd),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
            ),
            child: Text(
              widget.error!,
              style: TextStyle(color: theme.colorScheme.onErrorContainer),
            ),
          ),
          SizedBox(height: tokens.spacingMd),
        ],
        TextField(
          key: const ValueKey('invite_code_input'),
          controller: _controller,
          autofocus: true,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Invitation link or code',
            border: OutlineInputBorder(),
            prefixIcon: Icon(QuarkIcons.link),
          ),
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
        ),
        SizedBox(height: tokens.spacingLg),
        FilledButton(
          key: const ValueKey('invite_code_submit'),
          onPressed: widget.isSubmitting ? null : _submit,
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : const Text('Continue'),
        ),
        SizedBox(height: tokens.spacingSm),
        TextButton(
          key: const ValueKey('invite_code_back'),
          onPressed: widget.isSubmitting ? null : widget.onBackToSignIn,
          child: const Text('Back to sign in'),
        ),
      ],
    );
  }
}
