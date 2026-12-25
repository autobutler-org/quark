import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/offline_map_controller.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The admin's "Offline map" card in Settings' Maintenance group (#4278).
///
/// Owns an [OfflineMapController]. Says which region's map the Quark holds,
/// offers the catalog's regions by name, downloads the picked one as a job
/// whose progress shows here and in Jobs, offers an update when the catalog
/// has a newer version of the installed region, and removes the map after
/// asking. The Locations map draws from this map, so with one installed no
/// request leaves the household.
///
/// Key prefixes: `offline_map_status` on the installed-map line,
/// `offline_map_region` on the region list, `offline_map_install`,
/// `offline_map_remove` and `offline_map_retry` on the buttons,
/// `offline_map_progress` on the download's progress bar, `offline_map_empty`
/// when the catalog lists no regions, and `offline_map_error` on the error
/// line.
class OfflineMapSection extends StatefulWidget {
  /// Creates the card, with the real services unless [controller] is given.
  const OfflineMapSection({this.controller, this.embedded = false, super.key});

  /// Injected for tests. Created and disposed here when null.
  final OfflineMapController? controller;

  /// When true, renders a titled card directly inside a parent [QuarkSection]
  /// instead of nesting another [QuarkSection].
  final bool embedded;

  @override
  State<OfflineMapSection> createState() => _OfflineMapSectionState();
}

class _OfflineMapSectionState extends State<OfflineMapSection> {
  late final OfflineMapController _controller =
      widget.controller ?? OfflineMapController();

  @override
  void initState() {
    super.initState();
    _controller.start();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _remove() async {
    final confirmed = await confirmAction(
      context,
      title: 'Remove the offline map?',
      message:
          'The Locations map will show your photos on a blank background '
          'until a map is downloaded again.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (confirmed != true) return;
    await _controller.remove();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final installed = c.installed;
        final selected = c.selected;
        final progress = c.installProgress;
        final error = c.error;
        final busy = c.isWorking || progress != null;
        final showRetry = c.hasNoRegions || (error != null && !c.hasLoaded);
        final status = switch (installed) {
          null =>
            'No map is downloaded yet, so Locations shows your photos on a '
                'blank background.',
          final i when !i.isFromCatalog => 'A map added by hand is installed.',
          final i =>
            'Installed: ${i.name} (${StorageDevice.formatBytes(i.bytes)})'
                '${c.updateAvailable ? '. A newer version is available.' : '.'}',
        };
        final tokens = QuarkTokens.of(context);
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.embedded) ...[
              Text(
                'Offline map',
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
              SizedBox(height: tokens.spacingXs),
            ],
            const Text(
              'The Locations map is drawn from a map kept on your Quark, '
              'so no map website sees where you look. Pick your region to '
              'download it.',
            ),
            SizedBox(height: tokens.spacingSm),
            if (c.isLoading)
              const QuarkLoader(size: 20)
            else ...[
              if (c.hasLoaded) ...[
                Text(status, key: const ValueKey('offline_map_status')),
                if (c.packs.isNotEmpty) ...[
                  SizedBox(height: tokens.spacingSm),
                  QuarkDropdownField<String>(
                    key: const ValueKey('offline_map_region'),
                    labelText: 'Region',
                    initialValue: selected?.id,
                    items: [
                      for (final pack in c.packs)
                        DropdownMenuItem(
                          value: pack.id,
                          child: Text(
                            '${pack.name} (${StorageDevice.formatBytes(pack.bytes)})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: busy ? null : c.select,
                  ),
                  if (selected != null && selected.description.isNotEmpty) ...[
                    SizedBox(height: tokens.spacingSm),
                    Text(
                      selected.description,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ] else if (c.hasNoRegions) ...[
                  SizedBox(height: tokens.spacingSm),
                  Text(
                    Errors.mapCatalogEmpty,
                    key: const ValueKey('offline_map_empty'),
                    style: TextStyle(color: tokens.mutedForeground),
                  ),
                ],
              ],
              if (error != null) ...[
                if (c.hasLoaded) SizedBox(height: tokens.spacingSm),
                Text(
                  Errors.message(error, c.errorAction),
                  key: const ValueKey('offline_map_error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              if (c.packs.isNotEmpty || installed != null || showRetry) ...[
                SizedBox(height: tokens.spacingSm),
                Wrap(
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingSm,
                  children: [
                    if (c.packs.isNotEmpty)
                      FilledButton.icon(
                        key: const ValueKey('offline_map_install'),
                        onPressed: busy || c.selectedIsCurrent
                            ? null
                            : c.install,
                        icon: const Icon(QuarkIcons.download_outlined),
                        label: Text(
                          c.selectedIsCurrent
                              ? 'Up to date'
                              : selected?.id == installed?.id
                              ? 'Update map'
                              : 'Download map',
                        ),
                      ),
                    if (installed != null)
                      OutlinedButton.icon(
                        key: const ValueKey('offline_map_remove'),
                        onPressed: busy ? null : _remove,
                        icon: const Icon(QuarkIcons.delete_outline),
                        label: const Text('Remove map'),
                      ),
                    if (showRetry)
                      OutlinedButton(
                        key: const ValueKey('offline_map_retry'),
                        onPressed: busy ? null : c.load,
                        child: const Text('Try again'),
                      ),
                  ],
                ),
              ],
              if (progress != null) ...[
                SizedBox(height: tokens.spacingSm),
                LinearProgressIndicator(
                  key: const ValueKey('offline_map_progress'),
                  value: progress,
                ),
                SizedBox(height: tokens.spacingSm),
                Text(
                  c.justQueued
                      ? 'Downloading. You can leave this page; its '
                            'progress also shows in Jobs.'
                      : 'Downloading.',
                ),
              ],
            ],
          ],
        );
        if (widget.embedded) {
          return Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: content,
            ),
          );
        }
        return SettingsCallout(title: 'Offline map', child: content);
      },
    );
  }
}
