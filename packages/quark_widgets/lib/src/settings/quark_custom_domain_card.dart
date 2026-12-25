import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/custom_domain_verification_status.dart';
import '../theme/quark_tokens.dart';
import 'quark_custom_domain_card/custom_domain_badge.dart';
import 'quark_custom_domain_card/custom_domain_form.dart';
import 'quark_custom_domain_card/custom_domain_record_box.dart';

/// Admin card for configuring a tailnet-only custom subdomain on Settings ›
/// Network (#1558): subdomain input with inline validation, Save / Clear /
/// Check DNS controls, copyable CNAME record instructions, a live verification
/// badge, and a concise tailnet-only note.
///
/// All state and error copy belong to the caller: [domain], [cnameTarget],
/// [status], and [error] in; [onSave], [onClear], [onCheckDns], [onRetry], and
/// [onCopy] out.
///
/// Key prefixes: `custom_domain_badge_<status>`, `custom_domain_input`,
/// `custom_domain_save`, `custom_domain_clear`, `custom_domain_check_dns`,
/// `custom_domain_retry`, `custom_domain_error`, `custom_domain_status_detail`,
/// `custom_domain_record_box`, `custom_domain_record_type`,
/// `custom_domain_record_name`, `custom_domain_record_target`,
/// `custom_domain_copy_name`, and `custom_domain_copy_target`.
///
/// ```dart
/// QuarkCustomDomainCard(
///   status: CustomDomainVerificationStatus.notPropagated,
///   domain: 'home.mydomain.com',
///   cnameTarget: 'quark-abcd1234.tailnet.ts.net',
///   onSave: saveDomain,
///   onClear: clearDomain,
///   onCheckDns: checkDns,
///   onCopy: copy,
/// );
/// ```
class QuarkCustomDomainCard extends StatelessWidget {
  /// Creates the custom domain card.
  const QuarkCustomDomainCard({
    required this.status,
    this.domain = '',
    this.cnameTarget,
    this.resolvedTarget,
    this.statusDetail,
    this.isLoading = false,
    this.isSaving = false,
    this.isChecking = false,
    this.error,
    this.onRetry,
    this.onSave,
    this.onClear,
    this.onCheckDns,
    this.onCopy,
    this.copyUnavailableReason,
    super.key,
  });

  /// Live DNS verification state reported by the Quark.
  final CustomDomainVerificationStatus status;

  /// The saved custom subdomain, or empty when none is configured.
  final String domain;

  /// The Quark's MagicDNS hostname (`*.ts.net`) when remote access is
  /// connected, or null when unavailable.
  final String? cnameTarget;

  /// The CNAME target DNS actually returned, when resolved.
  final String? resolvedTarget;

  /// Optional extra explanation for the current verification state.
  final String? statusDetail;

  /// Whether initial status is loading.
  final bool isLoading;

  /// Whether a save or clear call is in flight.
  final bool isSaving;

  /// Whether a live DNS verification check is in flight.
  final bool isChecking;

  /// Why loading, saving, or clearing failed, written by the caller, or null.
  final String? error;

  /// Retries loading after an initial load failure.
  final VoidCallback? onRetry;

  /// Called with the normalized subdomain when the admin taps Save.
  final ValueChanged<String>? onSave;

  /// Called when the admin taps Clear.
  final VoidCallback? onClear;

  /// Called when the admin taps Check DNS.
  final VoidCallback? onCheckDns;

  /// Copies a CNAME record value to the clipboard.
  final Future<void> Function(String text)? onCopy;

  /// Why copying is unavailable right now, which disables copy buttons.
  final String? copyUnavailableReason;

  String? _statusMessage() {
    if (domain.isEmpty) return null;
    final detail = statusDetail;
    return switch (status) {
      CustomDomainVerificationStatus.verified =>
        cnameTarget != null && cnameTarget!.isNotEmpty
            ? 'CNAME record verified and pointing to $cnameTarget.'
            : 'CNAME record verified.',
      CustomDomainVerificationStatus.mismatch =>
        resolvedTarget != null &&
                resolvedTarget!.isNotEmpty &&
                cnameTarget != null &&
                cnameTarget!.isNotEmpty
            ? 'CNAME currently points to $resolvedTarget instead of $cnameTarget.'
            : (detail ?? 'CNAME points to a different target.'),
      CustomDomainVerificationStatus.notPropagated =>
        detail ??
            'No matching CNAME record found yet. DNS updates can take a few '
                'minutes to propagate.',
      CustomDomainVerificationStatus.pendingTarget =>
        'Turn on and connect remote access to see the target hostname for '
            'your CNAME record.',
      CustomDomainVerificationStatus.unconfigured => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final caption = TextStyle(color: tokens.secondaryForeground, fontSize: 13);
    final error = this.error;
    final cnameTarget = this.cnameTarget;
    final initialErrorOnly =
        error != null &&
        domain.isEmpty &&
        status == CustomDomainVerificationStatus.unconfigured &&
        onRetry != null;
    final statusMessage = _statusMessage();
    final statusColor = switch (status) {
      CustomDomainVerificationStatus.verified => tokens.success,
      CustomDomainVerificationStatus.mismatch => tokens.error,
      _ => tokens.secondaryForeground,
    };

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingMd,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingXs,
              children: [
                Text(
                  'Custom domain',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (!isLoading && !initialErrorOnly)
                  CustomDomainBadge(status: status),
              ],
            ),
            if (isLoading)
              const Center(child: QuarkLoader())
            else if (initialErrorOnly) ...[
              Text(
                error,
                key: const ValueKey('custom_domain_error'),
                style: TextStyle(color: tokens.error),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  key: const ValueKey('custom_domain_retry'),
                  onPressed: onRetry,
                  icon: const Icon(QuarkIcons.refresh, size: 16),
                  label: const Text('Retry'),
                ),
              ),
            ] else ...[
              if (error != null)
                Text(
                  error,
                  key: const ValueKey('custom_domain_error'),
                  style: TextStyle(color: tokens.error),
                ),
              CustomDomainForm(
                savedDomain: domain,
                isSaving: isSaving,
                isChecking: isChecking,
                onSave: onSave,
                onClear: onClear,
                onCheckDns: onCheckDns,
              ),
              if (statusMessage != null)
                Text(
                  statusMessage,
                  key: const ValueKey('custom_domain_status_detail'),
                  style: TextStyle(color: statusColor, fontSize: 13),
                ),
              if (domain.isNotEmpty &&
                  cnameTarget != null &&
                  cnameTarget.isNotEmpty)
                CustomDomainRecordBox(
                  domain: domain,
                  cnameTarget: cnameTarget,
                  onCopy: onCopy,
                  copyUnavailableReason: copyUnavailableReason,
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: tokens.spacingSm,
                children: [
                  Icon(
                    QuarkIcons.info_outline,
                    size: 18,
                    color: tokens.secondaryForeground,
                  ),
                  Expanded(
                    child: Text(
                      'Private remote access only: your custom subdomain resolves only for '
                      'devices on your private remote-access network and does '
                      'not expose your Quark to the public internet.',
                      style: caption,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
