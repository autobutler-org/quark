import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One titled disclosure section on the Privacy Policy page.
class PrivacyDisclosureSection extends StatelessWidget {
  /// Creates a disclosure section.
  const PrivacyDisclosureSection({
    required this.title,
    required this.icon,
    required this.children,
    this.highlighted = false,
    super.key,
  });

  /// Section heading shown above [children].
  final String title;

  /// Leading icon from `QuarkIcons`.
  final IconData icon;

  /// Content blocks rendered inside the section.
  final List<Widget> children;

  /// Subtle accent border when the user jumped directly to this section.
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Container(
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(
          color: highlighted ? tokens.primary : tokens.border,
          width: highlighted ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: tokens.primary),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tokens.cardForeground,
                    ),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.spacingMd),
          ...children,
        ],
      ),
    );
  }
}

/// One titled paragraph block inside a [PrivacyDisclosureSection].
class PrivacyTopic extends StatelessWidget {
  /// Creates a topic block.
  const PrivacyTopic({
    required this.title,
    required this.body,
    this.isLast = false,
    super.key,
  });

  /// Short topic heading.
  final String title;

  /// Plain-language explanation.
  final String body;

  /// Omits bottom spacing when true.
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: tokens.cardForeground,
            ),
          ),
          SizedBox(height: tokens.spacingXs),
          Text(
            body,
            style: theme.textTheme.bodyMedium?.copyWith(
              height: 1.5,
              color: tokens.secondaryForeground,
            ),
          ),
        ],
      ),
    );
  }
}

/// One OS permission disclosure row inside the Permissions section.
class PrivacyPermissionRow extends StatelessWidget {
  /// Creates a permission disclosure row.
  const PrivacyPermissionRow({
    required this.icon,
    required this.title,
    required this.platforms,
    required this.purpose,
    required this.whenUsed,
    this.isLast = false,
    super.key,
  });

  /// Icon representing the permission capability.
  final IconData icon;

  /// Human-readable permission group name.
  final String title;

  /// Platforms that declare this permission (e.g. `iOS & Android`).
  final String platforms;

  /// Why Quark declares this permission.
  final String purpose;

  /// When Quark actually accesses it.
  final String whenUsed;

  /// Omits the trailing divider when true.
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(icon, size: 18, color: tokens.primary),
            ),
            SizedBox(width: tokens.spacingSm + 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: tokens.spacingSm,
                    runSpacing: tokens.spacingXs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.cardForeground,
                        ),
                      ),
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingSm,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.sidebar,
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                          border: Border.all(color: tokens.border),
                        ),
                        child: Text(
                          platforms,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: tokens.secondaryForeground,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: tokens.spacingXs),
                  Text(
                    purpose,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      height: 1.45,
                      color: tokens.secondaryForeground,
                    ),
                  ),
                  SizedBox(height: tokens.spacingXs),
                  Text(
                    'When used: $whenUsed',
                    style: theme.textTheme.bodySmall?.copyWith(
                      height: 1.4,
                      color: tokens.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (!isLast) ...[
          SizedBox(height: tokens.spacingMd),
          Divider(height: 1, color: tokens.border),
          SizedBox(height: tokens.spacingMd),
        ],
      ],
    );
  }
}
