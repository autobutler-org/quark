import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Compact header bar rendered at the top of the right-hand embedded viewer
/// pane in the Files tree split view (#3242).
///
/// Shows the file tree sidebar toggle button (`file_tree_sidebar_toggle`), the
/// file's icon and title (`embedded_viewer_title`), any viewer/editor-specific
/// [actions], optional [EmbeddedFilePaneScope.extraActions], a fallback
/// Download button (`embedded_viewer_download`) unless [hasDownloadAction] is
/// already true, and an Open in full page button (`embedded_viewer_open_full`).
class EmbeddedFileViewerHeader extends StatelessWidget {
  /// Creates an embedded viewer header bar.
  const EmbeddedFileViewerHeader({
    required this.title,
    this.fileNameForIcon,
    this.actions = const [],
    this.hasDownloadAction = false,
    this.isSidebarCollapsed,
    this.onToggleSidebar,
    super.key,
  });

  /// Display title shown beside the file icon (empty in the no-selection state).
  final String title;

  /// File name used to pick the leading [QuarkFileIcon]; null omits the icon.
  final String? fileNameForIcon;

  /// Viewer or editor bar actions placed before the download and fullscreen
  /// controls.
  final List<Widget> actions;

  /// Whether [actions] or the viewer body already provides a download control.
  final bool hasDownloadAction;

  /// Explicit collapsed flag when rendered outside [EmbeddedFilePaneScope].
  final bool? isSidebarCollapsed;

  /// Explicit toggle callback when rendered outside [EmbeddedFilePaneScope].
  final VoidCallback? onToggleSidebar;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final scope = EmbeddedFilePaneScope.maybeOf(context);
    final collapsed = isSidebarCollapsed ?? scope?.isSidebarCollapsed ?? false;
    final toggle = onToggleSidebar ?? scope?.onToggleSidebar;
    final iconName = fileNameForIcon;

    final trailingActions = <Widget>[
      ...actions,
      ...?scope?.extraActions,
      if (!hasDownloadAction && scope?.onDownload != null)
        QuarkBarIconButton(
          key: const ValueKey('embedded_viewer_download'),
          icon: QuarkIcons.download_outlined,
          tooltip: 'Download',
          onPressed: scope!.onDownload,
        ),
      if (scope?.onOpenFullPage != null)
        QuarkBarIconButton(
          key: const ValueKey('embedded_viewer_open_full'),
          icon: QuarkIcons.fullscreen,
          tooltip: 'Open in full page',
          onPressed: scope!.onOpenFullPage,
        ),
    ];

    return Container(
      constraints: const BoxConstraints(minHeight: QuarkAppBarBottom.height),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final toggleWidth = toggle != null
              ? QuarkBarIconButton.tapTargetSize
              : 0.0;
          final minTitleReserve = math.min(180.0, constraints.maxWidth * 0.35);
          final actionsMaxWidth = math.max(
            0.0,
            constraints.maxWidth - toggleWidth - minTitleReserve,
          );

          return Row(
            children: [
              if (toggle != null)
                QuarkBarIconButton(
                  key: const ValueKey('file_tree_sidebar_toggle'),
                  icon: collapsed ? QuarkIcons.menu : QuarkIcons.menu_open,
                  tooltip: collapsed ? 'Show file tree' : 'Hide file tree',
                  onPressed: toggle,
                ),
              Expanded(
                child: Row(
                  children: [
                    if (iconName != null) ...[
                      QuarkFileIcon(
                        kind: fileIconKindForName(iconName),
                        size: 18,
                      ),
                      SizedBox(width: tokens.spacingSm),
                    ],
                    Expanded(
                      child: Text(
                        title,
                        key: const ValueKey('embedded_viewer_title'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: tokens.foreground,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (trailingActions.isNotEmpty)
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: actionsMaxWidth),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: trailingActions,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
