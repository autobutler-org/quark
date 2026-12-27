import 'package:material_ui/material_ui.dart';
import 'package:quark/services/sbom_service.dart';
import 'package:quark/widgets/settings/help_support_card.dart';
import 'package:quark/widgets/settings/sbom_expansion_tile.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The About tab of Settings (#2350): this app's version, help, terms of
/// service, privacy policy (#3988), the API explorer (#4077), third-party data
/// attributions (#4510), and the software bill of materials.
class SettingsAboutTab extends StatelessWidget {
  /// The upstream project URL for the external lensfun lens database.
  static const lensfunUrl = 'https://lensfun.github.io/';

  /// Creates the tab.
  const SettingsAboutTab({
    required this.appVersion,
    required this.appReleaseUrl,
    required this.onOpenReleaseNotes,
    required this.onOpenTerms,
    required this.onOpenPrivacy,
    required this.onOpenApiExplorer,
    required this.isLoadingSbom,
    required this.sbomError,
    required this.flutterSbom,
    required this.goSbom,
    this.header,
    super.key,
  });

  /// How this app's version reads, or null where no bundle answers, which
  /// hides the row.
  final String? appVersion;

  /// Where [appVersion]'s release notes live, or null for a dev build.
  final String? appReleaseUrl;

  /// Opens release notes at the given URL.
  final ValueChanged<String> onOpenReleaseNotes;

  /// Opens the terms of service.
  final VoidCallback onOpenTerms;

  /// Opens the privacy policy and security disclosures.
  final VoidCallback onOpenPrivacy;

  /// Opens the API explorer.
  final VoidCallback onOpenApiExplorer;

  /// Whether the bill of materials is being read.
  final bool isLoadingSbom;

  /// Why part of it could not be read, one line per source, or null.
  final String? sbomError;

  /// The app's dependencies, or null when they could not be read.
  final List<FlutterPackage>? flutterSbom;

  /// The Quark's dependencies, or null when they could not be read.
  final GoSbom? goSbom;

  /// Shown above the tab's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final flutterSbom = this.flutterSbom;
    final goSbom = this.goSbom;
    final sectionGap = SizedBox(height: tokens.spacingMd);
    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (header != null) ...[header!, sectionGap],
        QuarkSection(
          title: 'Quark',
          // Tapping the version is the whole affordance here: a button under
          // a one-line header would outweigh the line it annotates (#1756).
          child: appVersion == null
              ? const SizedBox.shrink()
              : Align(
                  alignment: Alignment.centerLeft,
                  child: InkWell(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    onTap: appReleaseUrl == null
                        ? null
                        : () => onOpenReleaseNotes(appReleaseUrl!),
                    child: Text(
                      appVersion!,
                      style: appReleaseUrl == null
                          ? theme.textTheme.bodySmall
                          : theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.primary,
                              decoration: TextDecoration.underline,
                              decorationColor: theme.colorScheme.primary,
                            ),
                    ),
                  ),
                ),
        ),
        sectionGap,
        QuarkSection(
          title: 'Help & Support',
          icon: QuarkIcons.info_outline,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const HelpSupportCard(),
              SizedBox(height: tokens.spacingSm),
              SettingsRow(
                leading: const Icon(QuarkIcons.gavel_outlined),
                title: const Text('Terms of Service'),
                chevron: true,
                onTap: onOpenTerms,
              ),
              const Divider(height: 1),
              SettingsRow(
                key: const ValueKey('settings_privacy_policy'),
                leading: const Icon(QuarkIcons.shield_outlined),
                title: const Text('Privacy Policy'),
                chevron: true,
                onTap: onOpenPrivacy,
              ),
              const Divider(height: 1),
              SettingsRow(
                key: const ValueKey('settings_api_explorer'),
                leading: const Icon(QuarkIcons.api),
                title: const Text('API Explorer'),
                subtitle: const Text(
                  "Browse and call this Quark's API as yourself",
                ),
                chevron: true,
                onTap: onOpenApiExplorer,
              ),
            ],
          ),
        ),
        sectionGap,
        QuarkSection(
          title: 'Data & Attributions',
          icon: QuarkIcons.info_outline,
          child: SettingsRow(
            key: const ValueKey('settings_lensfun_attribution'),
            leading: const Icon(QuarkIcons.camera_alt_outlined),
            title: const Text('lensfun lens database'),
            subtitle: const Text(
              'Automatic lens correction profiles · CC-BY-SA 3.0',
            ),
            chevron: true,
            onTap: () => onOpenReleaseNotes(lensfunUrl),
          ),
        ),
        sectionGap,
        QuarkSection(
          title: 'Software Bill of Materials',
          icon: QuarkIcons.info_outline,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isLoadingSbom)
                Center(
                  child: Padding(
                    padding: EdgeInsets.all(tokens.spacingMd),
                    child: const QuarkLoader(),
                  ),
                )
              else ...[
                if (sbomError != null)
                  Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacingSm),
                    child: Text(
                      sbomError!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                if (flutterSbom != null)
                  SbomExpansionTile(
                    title: 'Flutter dependencies',
                    subtitle: '${flutterSbom.length} packages',
                    items: [
                      for (final p in flutterSbom)
                        SbomEntry(name: p.name, version: p.version),
                    ],
                  ),
                SizedBox(height: tokens.spacingSm),
                if (goSbom != null)
                  SbomExpansionTile(
                    title: 'Go dependencies',
                    subtitle:
                        '${goSbom.dependencies.length} packages · ${goSbom.goVersion}',
                    items: [
                      for (final d in goSbom.dependencies)
                        SbomEntry(name: d.path, version: d.version),
                    ],
                  ),
                if (goSbom == null && flutterSbom == null)
                  const Text('No SBOM data available.'),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
