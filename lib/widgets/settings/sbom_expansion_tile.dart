import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One dependency in a software bill of materials.
class SbomEntry {
  /// Creates an entry for a package.
  const SbomEntry({required this.name, required this.version});

  /// The package name, as the ecosystem spells it.
  final String name;

  /// The resolved version.
  final String version;
}

/// A collapsed list of dependencies, headed by a count.
///
/// Settings shows one of these per ecosystem. Collapsed by default because a
/// bill of materials runs to hundreds of rows and is reference material, not
/// something anyone reads on the way past.
class SbomExpansionTile extends StatelessWidget {
  /// Creates the tile for [items].
  const SbomExpansionTile({
    required this.title,
    required this.subtitle,
    required this.items,
    super.key,
  });

  /// The ecosystem, for instance 'Go dependencies'.
  final String title;

  /// The line under the title, usually a count.
  final String subtitle;

  /// The dependencies, rendered in the order given.
  final List<SbomEntry> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
        childrenPadding: EdgeInsets.zero,
        shape: const Border(),
        collapsedShape: const Border(),
        title: Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: tokens.mutedForeground,
          ),
        ),
        children: [
          for (final item in items) ...[
            const Divider(height: 1),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: tokens.spacingMd,
              ),
              minTileHeight: kMinInteractiveDimension,
              minVerticalPadding: tokens.spacingSm,
              title: Text(item.name, style: theme.textTheme.bodySmall),
              trailing: Text(
                item.version,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.mutedForeground,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
