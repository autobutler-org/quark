import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// A warning card shown above a channel's composer when one or more members'
/// identity keys changed unexpectedly (#2748).
///
/// Explains in plain words that Quark stopped sharing or accepting channel
/// keys with the affected member(s) until the user reviews and verifies the
/// new safety number. [onReview] opens the verification dialog.
///
/// Key prefixes: `identity_warning_banner` on the card and
/// `identity_warning_review` on the `"Review key"` button.
///
/// ```dart
/// QuarkIdentityWarningBanner(
///   memberNames: const ['Bob'],
///   onReview: () => openVerifyDialog('bob'),
/// );
/// ```
class QuarkIdentityWarningBanner extends StatelessWidget {
  /// Creates the banner for [memberNames].
  const QuarkIdentityWarningBanner({
    required this.memberNames,
    required this.onReview,
    super.key,
  });

  /// Display names of the members whose identity keys changed in this channel.
  final List<String> memberNames;

  /// Called when `"Review key"` is tapped.
  final VoidCallback onReview;

  /// The banner's heading for [memberNames].
  static String titleFor(List<String> memberNames) => memberNames.length == 1
      ? "${memberNames.first}'s identity key changed"
      : 'Identity keys changed';

  /// The banner's explanation for [memberNames].
  static String bodyFor(List<String> memberNames) {
    if (memberNames.isEmpty) {
      return 'Quark stopped sharing or accepting channel keys until you '
          'verify the new identity key.';
    }
    if (memberNames.length == 1) {
      return 'Quark stopped sharing or accepting channel keys with '
          '${memberNames.first} until you verify their new identity key.';
    }
    final summary = memberNames.length == 2
        ? '${memberNames[0]} and ${memberNames[1]}'
        : '${memberNames[0]}, ${memberNames[1]} and '
              '${memberNames.length - 2} more';
    return 'Quark stopped sharing or accepting channel keys with $summary '
        'until you verify their new identity keys.';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      key: const ValueKey('identity_warning_banner'),
      padding: EdgeInsets.fromLTRB(
        tokens.spacingSm,
        tokens.spacingSm,
        tokens.spacingSm,
        0,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.card,
          border: Border.all(color: tokens.warning),
          borderRadius: BorderRadius.circular(tokens.radiusMd),
        ),
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(QuarkIcons.warning_amber, size: 20, color: tokens.warning),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      titleFor(memberNames),
                      style: TextStyle(
                        color: tokens.foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: tokens.spacingXs),
                    Text(
                      bodyFor(memberNames),
                      style: TextStyle(color: tokens.mutedForeground),
                    ),
                    TextButton.icon(
                      key: const ValueKey('identity_warning_review'),
                      onPressed: onReview,
                      icon: const Icon(QuarkIcons.shield_outlined, size: 18),
                      label: const Text('Review key'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
