// cspell:ignore gcode toolpath EFGH IJKL MNOP Atuan Earthsea Atheneum Hainish Philharmoniker moto
// @dart=3.11
// cspell:words reallocated
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import 'calendar_demo_data.dart';
import 'widgets/album_sidebar_demo.dart';
import 'widgets/album_tree_demo.dart';
import 'widgets/book_view_demo.dart';
import 'widgets/comic_view_demo.dart';
import 'widgets/calendar_event_editor_demo.dart';
import 'widgets/collection_rules_form_demo.dart';
import 'widgets/chat_demo_data.dart';
import 'widgets/chat_layout_demo.dart';
import 'widgets/cleanup_review_list_demo.dart';
import 'widgets/cloud_import_wizard_demo.dart';
import 'widgets/duplicate_group_list_demo.dart';
import 'widgets/framed_viewport.dart';
import 'widgets/gcode_viewer_demo.dart';
import 'widgets/model_viewer_demo.dart';
import 'widgets/password_strength_demo.dart';
import 'widgets/photo_geometry_demo.dart';
import 'widgets/photo_markup_demo.dart';
import 'widgets/photo_retouch_demo.dart';
import 'widgets/photo_timeline_demo.dart';
import 'widgets/poll_editor_demo.dart';
import 'widgets/resizable_pane_demo.dart';
import 'widgets/split_view_demo.dart';
import 'widgets/token_swatches.dart';

/// One widget in the gallery: a live example built from fake data.
///
/// The builder is handed a `log` callback. Wire every callback the widget
/// exposes to it, so the gallery's event panel shows what the widget emits and
/// a callback that never fires is visible.
class GalleryEntry {
  /// Creates an entry for [name], filed under [group], rendering [build].
  const GalleryEntry({
    required this.name,
    required this.group,
    required this.build,
  });

  /// The class name of the widget, matching its entry in `docs.g.dart`.
  final String name;

  /// The heading this entry is listed under, usually its `lib/src/` directory.
  final String group;

  /// Builds the example. Pass `log` to every callback the widget takes.
  final Widget Function(BuildContext context, void Function(String event) log)
  build;
}

/// Every widget the gallery can show.
///
/// A package test fails when a widget exported from `quark_widgets.dart` has no
/// entry here, so this list stays complete as widgets land.
final List<GalleryEntry> registry = [
  GalleryEntry(
    name: 'Theme tokens',
    group: 'Theme',
    build: (context, log) => const TokenSwatches(),
  ),

  GalleryEntry(
    name: 'EmptyStateWidget',
    group: 'Core',
    build: (context, log) => EmptyStateWidget(
      icon: QuarkIcons.folder,
      headline: 'This folder is empty',
      subtext: 'Upload a file to get started.',
      action: FilledButton(
        onPressed: () => log('EmptyStateWidget action tapped'),
        child: const Text('Upload'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkFileIcon',
    group: 'Core',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 16,
      children: [
        for (final kind in QuarkFileKind.values)
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              QuarkFileIcon(kind: kind, size: 32),
              const SizedBox(height: 4),
              Text(kind.name, style: const TextStyle(fontSize: 11)),
            ],
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkThumbnailUnavailable',
    group: 'Core',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 16,
      children: [
        for (final entry in const [
          (
            'hevc-aac.mov',
            QuarkFileKind.video,
            ThumbnailIssue.unsupportedFormat,
            "This video's format can't be previewed on this device. The file "
                'is fine and may play elsewhere.',
            'No preview on this device',
          ),
          (
            'truncated.mp4',
            QuarkFileKind.video,
            ThumbnailIssue.unreadable,
            "Couldn't read this file as a video. It may be damaged or "
                'incomplete, or not a video at all.',
            "Couldn't read this file",
          ),
          (
            'beach.jpg',
            QuarkFileKind.image,
            ThumbnailIssue.missing,
            "There's no preview for this photo. It may have been moved or "
                'deleted.',
            'No preview',
          ),
          (
            'sunset.jpg',
            QuarkFileKind.image,
            ThumbnailIssue.loadFailed,
            "Couldn't load this photo's preview right now. Try again later.",
            "Couldn't load preview",
          ),
        ]) ...[
          // A list row's leading slot: no room for the label.
          SizedBox(
            width: 40,
            height: 40,
            child: QuarkThumbnailUnavailable(
              name: entry.$1,
              kind: entry.$2,
              issue: entry.$3,
              reason: entry.$4,
              label: entry.$5,
            ),
          ),
          // A grid tile: the label shows.
          SizedBox(
            width: 160,
            height: 160,
            child: QuarkThumbnailUnavailable(
              name: entry.$1,
              kind: entry.$2,
              issue: entry.$3,
              reason: entry.$4,
              label: entry.$5,
              iconSize: 48,
            ),
          ),
        ],
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkAddTile',
    group: 'Core',
    build: (context, log) => Wrap(
      spacing: 8,
      children: [
        SizedBox(
          width: 96,
          height: 54,
          child: QuarkAddTile(
            tooltip: 'New slide',
            onPressed: () => log('QuarkAddTile(New slide).onPressed'),
          ),
        ),
        const SizedBox(
          width: 96,
          height: 54,
          child: QuarkAddTile(tooltip: 'New slide (view only)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkMenuButton',
    group: 'Core',
    build: (context, log) => Align(
      alignment: Alignment.topLeft,
      child: QuarkMenuButton(
        tooltip: 'Actions for vacation.jpg',
        entries: [
          const QuarkMenuEntry.header('Organize'),
          QuarkMenuEntry(
            label: 'Rename',
            icon: QuarkIcons.edit_outlined,
            onSelected: () => log('QuarkMenuEntry(Rename).onSelected'),
          ),
          QuarkMenuEntry(
            label: 'Share…',
            icon: QuarkIcons.person_outline,
            onSelected: () => log('QuarkMenuEntry(Share).onSelected'),
          ),
          const QuarkMenuEntry(
            label: 'Extracting...',
            busy: true,
            onSelected: null,
          ),
          const QuarkMenuEntry.divider(),
          QuarkMenuEntry(
            label: 'Delete',
            icon: QuarkIcons.delete_outline,
            destructive: true,
            onSelected: () => log('QuarkMenuEntry(Delete).onSelected'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkMenuRow',
    group: 'Core',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkMenuRow(
          key: const ValueKey('group_row_2'),
          menuKey: const ValueKey('group_menu_2'),
          leading: const Icon(QuarkIcons.group_outlined),
          title: 'Family',
          subtitle: '3 members',
          menuTooltip: 'Actions for Family',
          entries: [
            QuarkMenuEntry(
              label: 'Rename',
              onSelected: () => log('QuarkMenuEntry(Rename).onSelected'),
            ),
            QuarkMenuEntry(
              label: 'Delete',
              destructive: true,
              onSelected: () => log('QuarkMenuEntry(Delete).onSelected'),
            ),
          ],
        ),
        const QuarkMenuRow(
          leading: Icon(QuarkIcons.person_outline),
          title: 'grace',
          subtitle: 'Disabled',
          busy: true,
        ),
        const QuarkMenuRow(
          leading: Icon(QuarkIcons.group_outlined),
          title: 'Everyone',
          subtitle: 'Every account',
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkSubmenuButton',
    group: 'Core',
    build: (context, log) => Align(
      alignment: Alignment.topLeft,
      child: MenuAnchor(
        menuChildren: [
          QuarkSubmenuButton(
            leadingIcon: const Icon(QuarkIcons.shapes),
            menuChildren: [
              for (final shape in ['Rectangle', 'Oval', 'Star'])
                MenuItemButton(
                  onPressed: () => log('MenuItemButton($shape).onPressed'),
                  child: Text(shape),
                ),
            ],
            child: const Text('Shape'),
          ),
          QuarkSubmenuButton(
            leadingIcon: const Icon(QuarkIcons.add_image),
            menuChildren: [
              for (final source in ['This device', 'Quark'])
                MenuItemButton(
                  onPressed: () => log('MenuItemButton($source).onPressed'),
                  child: Text(source),
                ),
            ],
            child: const Text('Image'),
          ),
        ],
        builder: (context, menu, _) => TextButton(
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
          child: const Text('Insert'),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkTappable',
    group: 'Core',
    // Tab onto the card to see the focus ring; Enter or Space presses it.
    build: (context, log) {
      final tokens = QuarkTokens.of(context);
      return Align(
        alignment: Alignment.topLeft,
        child: Semantics(
          button: true,
          child: QuarkTappable(
            onTap: () => log('QuarkTappable.onTap'),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            child: Container(
              padding: EdgeInsets.all(tokens.spacingMd),
              decoration: BoxDecoration(
                color: tokens.card,
                border: Border.all(color: tokens.border),
                borderRadius: BorderRadius.circular(tokens.radiusMd),
              ),
              child: const Text('A card a keyboard can press'),
            ),
          ),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkLoader',
    group: 'Core',
    build: (context, log) => Wrap(
      spacing: 32,
      runSpacing: 24,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final size in const [24.0, 36.0, 64.0]) QuarkLoader(size: size),
        // The reduced-motion fallback: rings hold their tilt, opacity pulses.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: const QuarkLoader(size: 64),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkStorageBar',
    group: 'Core',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final fraction in const [0.2, 0.8, 0.95]) ...[
          Text('${(fraction * 100).round()}% used'),
          const SizedBox(height: 4),
          QuarkStorageBar(usedFraction: fraction),
          const SizedBox(height: 16),
        ],
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkStepIndicator',
    group: 'Core',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final index in const [0, 1, 2]) ...[
          QuarkStepIndicator(
            steps: const ['Create account', 'Recovery phrase', 'Theme'],
            currentIndex: index,
          ),
          const SizedBox(height: 24),
        ],
      ],
    ),
  ),
  GalleryEntry(
    name: 'CopyButton',
    group: 'Core',
    build: (context, log) => Wrap(
      spacing: 16,
      runSpacing: 16,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        CopyButton(
          text: 'quark-token-1234',
          onCopy: (value) async => log('CopyButton.onCopy($value)'),
        ),
        CopyButton(
          text: 'quark-token-1234',
          label: 'Copy phrase',
          variant: CopyButtonVariant.outlined,
          onCopy: (value) async => log('CopyButton.onCopy($value)'),
        ),
        CopyButton(
          text: 'quark-token-1234',
          unavailableReason: 'Clipboard unavailable — use HTTPS to enable',
          onCopy: (value) async => log('never called'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PasswordStrengthBar',
    group: 'Core',
    build: (context, log) => Wrap(
      spacing: 32,
      runSpacing: 24,
      children: [
        const PasswordStrengthDemo(),
        // The reduced-motion fallback: the fill jumps instead of sliding.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: const PasswordStrengthDemo(),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ConfirmDeleteDialog',
    group: 'Core',
    build: (context, log) => ConfirmDeleteDialog(
      title: 'Delete bob?',
      body:
          "bob won't be able to sign in again. The files they own stay on "
          'this Quark and become yours.',
      keyPrefix: 'delete_user',
      onConfirm: () => log('ConfirmDeleteDialog.onConfirm'),
      onCancel: () => log('ConfirmDeleteDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkDisconnectedView',
    group: 'Core',
    build: (context, log) => SizedBox(
      height: 520,
      child: QuarkDisconnectedView(
        hostAddress: 'https://quark.local',
        onRetry: () => log('QuarkDisconnectedView.onRetry'),
        onManageHosts: () => log('QuarkDisconnectedView.onManageHosts'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkDisconnectedBanner',
    group: 'Core',
    build: (context, log) => QuarkDisconnectedBanner(
      onRetry: () => log('QuarkDisconnectedBanner.onRetry'),
    ),
  ),

  GalleryEntry(
    name: 'QuarkInfoNote',
    group: 'Core',
    build: (context, log) => const QuarkInfoNote(
      text:
          'Items here are deleted for good after 30 days. Restore puts each '
          'one back in the folder it came from.',
    ),
  ),
  GalleryEntry(
    name: 'QuarkDangerButton',
    group: 'Core',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        QuarkDangerButton(
          label: 'Empty trash',
          icon: QuarkIcons.delete_forever_outlined,
          onPressed: () => log('QuarkDangerButton.onPressed'),
        ),
        const QuarkDangerButton(
          label: 'Empty trash (disabled)',
          onPressed: null,
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkAvatar',
    group: 'Core',
    build: (context, log) => Wrap(
      spacing: 16,
      runSpacing: 16,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // Initials on a color of the person's own, whatever the theme color.
        for (final (id, name) in const [
          ('ada', 'Ada Lovelace'),
          ('bob', 'Bob Byron'),
          ('cy', 'cy'),
        ])
          QuarkAvatar(id: id, name: name, size: 40),
        // A picture from the builder; the gallery has no network, so a
        // placeholder stands in for the app's cached image.
        QuarkAvatar(
          id: 'dee',
          name: 'Dee',
          size: 40,
          imageBuilder: (context, size) => ColoredBox(
            color: QuarkTokens.of(context).success,
            child: Icon(
              QuarkIcons.image_outlined,
              size: size * 0.6,
              color: QuarkTokens.of(context).primaryForeground,
            ),
          ),
        ),
        const QuarkAvatar(id: 'eve', name: 'Eve', size: 64),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkTintBadge',
    group: 'Core',
    build: (context, log) {
      final tokens = QuarkTokens.of(context);
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Row(
            mainAxisSize: MainAxisSize.min,
            children: [Text('Chat'), SizedBox(width: 8), QuarkTintBadge.beta()],
          ),
          for (final verdict in DriveHealthVerdict.values)
            QuarkTintBadge(
              key: ValueKey('drive_health_badge_${verdict.name}'),
              label: verdict.label,
              color: driveHealthVerdictColor(tokens, verdict),
              semanticLabel: '${verdict.label} drive health',
            ),
          for (final level in DataProtectionLevel.values)
            QuarkTintBadge(
              key: ValueKey('data_protection_badge_${level.name}'),
              label: level.label,
              color: dataProtectionLevelColor(tokens, level),
              semanticLabel: '${level.label} protection',
            ),
        ],
      );
    },
  ),

  GalleryEntry(
    name: 'ConnectionIndicator',
    group: 'Layout',
    build: (context, log) => Row(
      spacing: 8,
      children: [
        ConnectionIndicator(
          mode: ConnectionMode.local,
          label: 'Local',
          onTap: () => log('ConnectionIndicator.onTap'),
        ),
        const ConnectionIndicator(mode: ConnectionMode.remote, label: 'Remote'),
        const ConnectionIndicator(
          mode: ConnectionMode.offline,
          label: 'Offline',
        ),
        const Text('local (tappable), remote, offline'),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ConnectionStatusView',
    group: 'Layout',
    build: (context, log) => Column(
      spacing: 24,
      children: [
        ConnectionStatusView(
          mode: ConnectionMode.remote,
          label: 'Connected through remote access',
          detail:
              "You're away from home, so the app reaches your Quark through "
              'remote access.',
          remoteAccess: RemoteAccessState.on,
          onOpenSettings: () => log('ConnectionStatusView.onOpenSettings'),
        ),
        const Divider(),
        ConnectionStatusView(
          mode: ConnectionMode.local,
          label: 'Connected on your home network',
          detail: 'The status is still being read.',
          isCheckingRemoteAccess: true,
          onOpenSettings: () => log('ConnectionStatusView.onOpenSettings'),
        ),
        const Divider(),
        ConnectionStatusView(
          mode: ConnectionMode.offline,
          label: 'Your Quark is not reachable',
          detail: "The app can't reach your Quark right now.",
          remoteAccessError: "Couldn't load remote access status.",
          onOpenSettings: () => log('ConnectionStatusView.onOpenSettings'),
        ),
        const Divider(),
        ConnectionStatusView(
          mode: ConnectionMode.remote,
          label: 'Connected through remote access',
          detail: 'The status read failed, so the row offers a retry.',
          remoteAccessError: "Couldn't check remote access.",
          onRetryRemoteAccess: () =>
              log('ConnectionStatusView.onRetryRemoteAccess'),
          onOpenSettings: () => log('ConnectionStatusView.onOpenSettings'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkAccountButton',
    group: 'Layout',
    build: (context, log) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final dot in const [false, true])
          QuarkAccountButton(
            showDot: dot,
            onPressed: () => log('QuarkAccountButton(showDot: $dot).onPressed'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkAccountSheet',
    group: 'Layout',
    build: (context, log) => SizedBox(
      width: 390,
      child: QuarkAccountSheet(
        notifications: const Text(
          'Back up your Quark: the last was 9 days ago',
        ),
        runningJobs: 2,
        onOpenJobs: () => log('QuarkAccountSheet.onOpenJobs'),
        connection: const ConnectionIndicator(
          mode: ConnectionMode.remote,
          label: 'Remote',
        ),
        themeMode: ThemeMode.system,
        onThemeModeChanged: (mode) =>
            log('QuarkAccountSheet.onThemeModeChanged($mode)'),
        quarkName: 'Home',
        onSwitchQuark: () => log('QuarkAccountSheet.onSwitchQuark'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkCreateFab',
    group: 'Layout',
    build: (context, log) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final tooltip in const ['Create', 'Upload'])
          Padding(
            padding: const EdgeInsets.all(8),
            child: QuarkCreateFab(
              tooltip: tooltip,
              visible: true,
              onPressed: () => log('QuarkCreateFab($tooltip).onPressed'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkAppBar',
    group: 'Layout',
    build: (context, log) => SizedBox(
      height: 360,
      child: Scaffold(
        appBar: QuarkAppBar(
          label: 'Photos',
          icon: QuarkIcons.photo_library,
          // Refresh is a slot, not an action: it always lands beside the
          // brand button, and a page cannot move it.
          onRefresh: () => log('QuarkAppBar.onRefresh'),
          actions: [
            ThemeToggleButton(
              mode: ThemeMode.dark,
              onChanged: (mode) => log('ThemeToggleButton.onChanged($mode)'),
            ),
          ],
        ),
        drawer: QuarkDrawer(
          activeSection: QuarkDrawerSection.photos,
          hosts: const [HostItem(name: 'Home', address: 'quark.local')],
          activeHostIndex: 0,
          apps: const [QuarkDrawerSection.files, QuarkDrawerSection.photos],
          onSelect: (section) => log('QuarkDrawer ${section.name}'),
        ),
        body: const Center(child: Text('Tap the brand button')),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkAppBarTrailing',
    group: 'Layout',
    build: (context, log) => SizedBox(
      height: 200,
      child: QuarkAppBarTrailing(
        actions: [
          JobsBadge(
            runningCount: 1,
            onTap: () => log('QuarkAppBarTrailing JobsBadge.onTap'),
          ),
        ],
        child: Scaffold(
          appBar: QuarkAppBar(
            label: 'Health',
            icon: QuarkIcons.monitor_heart_outlined,
            onRefresh: () => log('QuarkAppBarTrailing page refresh'),
          ),
          body: const Center(
            child: Text('The badge comes from the scope, after the page'),
          ),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkAppBarBottom',
    group: 'Layout',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final width in const [1000.0, 360.0]) ...[
          Text(
            width >= QuarkAppBarBottom.collapseBreakpoint
                ? 'wide: the actions sit in the row'
                : 'narrow: they collapse into a labeled menu',
          ),
          const SizedBox(height: 8),
          FramedViewport(
            width: width,
            height: 200,
            child: Scaffold(
              appBar: QuarkAppBar(
                label: 'Files',
                icon: QuarkIcons.folder,
                bottom: QuarkAppBarBottom(
                  lead: const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Home / Documents'),
                  ),
                  actions: [
                    QuarkBarChip(
                      icon: QuarkIcons.upload_rounded,
                      label: 'Upload',
                      onPressed: () => log('QuarkAppBarBottom action: Upload'),
                    ),
                    QuarkBarChip(
                      icon: QuarkIcons.create_new_folder_outlined,
                      label: 'New folder',
                      onPressed: () =>
                          log('QuarkAppBarBottom action: New folder'),
                    ),
                  ],
                  menuChildren: [
                    MenuItemButton(
                      onPressed: () => log('QuarkAppBarBottom menu: List'),
                      child: quarkMenuLabel(
                        leading: const Icon(QuarkIcons.view_list_rounded),
                        label: const Text('List'),
                      ),
                    ),
                    MenuItemButton(
                      onPressed: () => log('QuarkAppBarBottom menu: Grid'),
                      child: quarkMenuLabel(
                        leading: const Icon(QuarkIcons.grid_view),
                        label: const Text('Grid'),
                      ),
                    ),
                  ],
                ),
              ),
              body: const SizedBox.shrink(),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBarTitle',
    group: 'Layout',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        QuarkBarTitle(
          title: 'Garden club letter',
          status: 'Saved',
          tooltip: 'Rename',
          onTap: () => log('QuarkBarTitle.onTap'),
        ),
        const QuarkBarTitle(title: 'Recipes', status: 'Read-only'),
        const QuarkBarTitle(title: 'No status'),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBarChip',
    group: 'Layout',
    build: (context, log) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        QuarkBarChip(
          icon: QuarkIcons.upload_rounded,
          label: 'Upload',
          onPressed: () => log('QuarkBarChip(Upload).onPressed'),
        ),
        QuarkBarChip(
          icon: QuarkIcons.folder_copy_outlined,
          label: 'Unified',
          tooltip: 'All your drives shown together',
          active: true,
          onPressed: () => log('QuarkBarChip(Unified).onPressed'),
        ),
        const QuarkBarChip(
          icon: QuarkIcons.create_new_folder_outlined,
          label: 'New folder',
          onPressed: null,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkStepper',
    group: 'Layout',
    build: (context, log) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkStepper(
          label: 'Rows',
          value: '3',
          semanticsLabel: 'Rows 3',
          valueKey: const ValueKey('slide_table_rows_value'),
          decrease: QuarkBarIconButton(
            key: const ValueKey('slide_table_rows_less'),
            icon: QuarkIcons.remove,
            tooltip: 'Fewer rows',
            onPressed: () => log('QuarkStepper(Rows).decrease'),
          ),
          increase: QuarkBarIconButton(
            key: const ValueKey('slide_table_rows_more'),
            icon: QuarkIcons.add,
            tooltip: 'More rows',
            onPressed: () => log('QuarkStepper(Rows).increase'),
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: QuarkStepper(
            value: '24',
            semanticsLabel: 'Font size 24',
            valueKey: const ValueKey('slide_format_font_size'),
            decrease: QuarkBarIconButton(
              icon: QuarkIcons.remove,
              tooltip: 'Smaller text',
              onPressed: () => log('QuarkStepper(Font size).decrease'),
            ),
            increase: const QuarkBarIconButton(
              icon: QuarkIcons.add,
              tooltip: 'Larger text',
              onPressed: null,
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBarSplitChip',
    group: 'Layout',
    build: (context, log) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        QuarkBarSplitChip(
          key: const ValueKey('gallery_upload'),
          icon: QuarkIcons.upload_rounded,
          label: 'Upload',
          onPressed: () => log('QuarkBarSplitChip(Upload).onPressed'),
          onSecondaryPressed: () =>
              log('QuarkBarSplitChip(Upload).onSecondaryPressed'),
        ),
        // One device: nothing to choose, so a plain chip.
        QuarkBarSplitChip(
          icon: QuarkIcons.create_new_folder_outlined,
          label: 'New folder',
          onPressed: () => log('QuarkBarSplitChip(New folder).onPressed'),
          onSecondaryPressed: null,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBarIconButton',
    group: 'Layout',
    build: (context, log) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        QuarkBarIconButton(
          icon: QuarkIcons.check_circle_outline,
          tooltip: 'Select',
          onPressed: () => log('QuarkBarIconButton(Select).onPressed'),
        ),
        QuarkBarIconButton(
          icon: QuarkIcons.search,
          tooltip: 'Search',
          onPressed: () => log('QuarkBarIconButton(Search).onPressed'),
        ),
        QuarkBarIconButton(
          icon: QuarkIcons.delete_outline,
          tooltip: 'Delete',
          destructive: true,
          onPressed: () => log('QuarkBarIconButton(Delete).onPressed'),
        ),
        const QuarkBarIconButton(
          icon: QuarkIcons.save,
          tooltip: 'Saving',
          isBusy: true,
          onPressed: null,
        ),
        const QuarkBarIconButton(
          icon: QuarkIcons.arrow_upward_rounded,
          tooltip: 'Up one level',
          onPressed: null,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBarMenuButton',
    group: 'Layout',
    build: (context, log) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        QuarkBarMenuButton(
          buttonKey: const ValueKey('vault_export'),
          icon: QuarkIcons.download_outlined,
          label: 'Export',
          menuChildren: [
            for (final format in ['json', 'csv'])
              MenuItemButton(
                key: ValueKey('vault_export_$format'),
                onPressed: () => log('QuarkBarMenuButton(Export).$format'),
                child: quarkMenuLabel(
                  leading: const Icon(QuarkIcons.download_outlined),
                  label: Text('Export as ${format.toUpperCase()}'),
                ),
              ),
          ],
        ),
        QuarkBarMenuButton(
          buttonKey: const ValueKey('chat_channel_settings'),
          icon: QuarkIcons.settings_outlined,
          tooltip: 'Channel settings',
          menuChildren: [
            MenuItemButton(
              onPressed: () => log('QuarkBarMenuButton(Settings).edit'),
              child: quarkMenuLabel(
                leading: const Icon(QuarkIcons.edit_outlined),
                label: const Text('Edit name and topic'),
              ),
            ),
          ],
        ),
        QuarkBarMenuButton(
          icon: QuarkIcons.insert_table,
          tooltip: 'Insert table (tool armed)',
          selected: true,
          menuChildren: [
            MenuItemButton(
              onPressed: () => log('QuarkBarMenuButton(Table).insert'),
              child: const Text('Insert 3 by 3'),
            ),
          ],
        ),
        const QuarkBarMenuButton(
          icon: QuarkIcons.more_vert,
          tooltip: 'More options (saving)',
          isBusy: true,
          menuChildren: [],
        ),
        const QuarkBarMenuButton(
          icon: QuarkIcons.view_column_outlined,
          tooltip: 'Columns (disabled)',
          enabled: false,
          menuChildren: [],
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBarSegmentedToggle',
    group: 'Layout',
    build: (context, log) => Align(
      alignment: Alignment.centerLeft,
      child: QuarkBarSegmentedToggle(
        segments: const [
          QuarkBarSegment(
            id: 'list',
            icon: QuarkIcons.view_list_rounded,
            label: 'List',
          ),
          QuarkBarSegment(
            id: 'grid',
            icon: QuarkIcons.grid_view,
            label: 'Grid',
          ),
        ],
        selectedId: 'list',
        onSelected: (id) => log('QuarkBarSegmentedToggle.onSelected($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBrandButton',
    group: 'Layout',
    build: (context, log) => Align(
      alignment: Alignment.centerLeft,
      child: QuarkBrandButton(
        label: 'Files',
        onTap: () => log('QuarkBrandButton.onTap'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkChoiceMenu',
    group: 'Layout',
    build: (context, log) => Wrap(
      spacing: 8,
      children: [
        QuarkChoiceMenu<String>(
          keyPrefix: 'gallery_choice_unit',
          icon: QuarkIcons.straighten_outlined,
          label: 'Units: mm',
          tooltip: 'Units the file is in',
          options: const [
            (id: 'mm', label: 'Millimeters', value: 'mm'),
            (id: 'in', label: 'Inches', value: 'in'),
          ],
          selected: 'mm',
          onChanged: (v) => log('QuarkChoiceMenu(Units).onChanged($v)'),
        ),
        QuarkChoiceMenu<String?>(
          keyPrefix: 'gallery_choice_keep',
          icon: QuarkIcons.image_outlined,
          label: 'Keep: HEIC',
          tooltip: 'Keep format (active)',
          options: const [
            (id: 'any', label: 'Any', value: null),
            (id: 'HEIC', label: 'HEIC', value: 'HEIC'),
            (id: 'JPEG', label: 'JPEG', value: 'JPEG'),
          ],
          selected: 'HEIC',
          active: true,
          onChanged: (v) => log('QuarkChoiceMenu(Keep).onChanged($v)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkChrome',
    group: 'Layout',
    build: (context, log) {
      final tokens = QuarkTokens.of(context);
      // The same controls twice: on a card, and on the chrome color under a
      // QuarkChrome. Pick a theme color in the theme panel to tell them apart.
      final controls = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          QuarkBrandButton(
            label: 'Files',
            onTap: () => log('QuarkBrandButton.onTap'),
          ),
          QuarkBarIconButton(
            icon: QuarkIcons.search,
            tooltip: 'Search',
            onPressed: () => log('search'),
          ),
          const QuarkBarIconButton(
            icon: QuarkIcons.delete_outline,
            tooltip: 'Delete',
            onPressed: null,
          ),
          QuarkBarChip(
            icon: QuarkIcons.check_circle_outline,
            label: 'Select',
            active: true,
            keepLabel: true,
            onPressed: () => log('select'),
          ),
        ],
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingMd,
        children: [
          ColoredBox(color: tokens.card, child: controls),
          QuarkChrome(
            child: ColoredBox(color: tokens.chrome, child: controls),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkZoomView',
    group: 'Layout',
    build: (context, log) => SizedBox(
      height: 220,
      child: QuarkZoomView(
        maxScale: 8,
        onZoomedInChanged: (zoomedIn) =>
            log('QuarkZoomView.onZoomedInChanged($zoomedIn)'),
        child: const Center(child: Icon(QuarkIcons.image_outlined, size: 96)),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkCheckerboard',
    group: 'Layout',
    build: (context, log) => SizedBox(
      height: 220,
      // A white glyph and a black one, so the board can be judged the way it
      // is used: transparent artwork that could be either.
      child: QuarkCheckerboard(
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final color in const [Colors.white, Colors.black])
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Icon(Icons.auto_awesome, size: 72, color: color),
                ),
            ],
          ),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkDrawer',
    group: 'Layout',
    // Three apps put first, the rest under "More apps", and an admin's Manage
    // rows. The open, pinned and order states live here, as they live in the app.
    build: (context, log) {
      var showMore = false;
      var pinned = <QuarkDrawerSection>[
        QuarkDrawerSection.files,
        QuarkDrawerSection.calendar,
      ];
      var allSections = const [
        QuarkDrawerSection.files,
        QuarkDrawerSection.photos,
        QuarkDrawerSection.music,
        QuarkDrawerSection.videos,
        QuarkDrawerSection.calendar,
        QuarkDrawerSection.docs,
        QuarkDrawerSection.sheets,
        QuarkDrawerSection.slides,
        QuarkDrawerSection.books,
        QuarkDrawerSection.feeds,
        QuarkDrawerSection.chat,
        QuarkDrawerSection.vault,
      ];
      const pinnable = {
        QuarkDrawerSection.files,
        QuarkDrawerSection.photos,
        QuarkDrawerSection.calendar,
        QuarkDrawerSection.docs,
        QuarkDrawerSection.sheets,
        QuarkDrawerSection.slides,
        QuarkDrawerSection.books,
        QuarkDrawerSection.feeds,
        QuarkDrawerSection.chat,
        QuarkDrawerSection.vault,
      };
      return StatefulBuilder(
        builder: (context, setState) {
          final apps = pinned.isEmpty
              ? allSections
              : [
                  if (!pinned.contains(QuarkDrawerSection.photos))
                    QuarkDrawerSection.photos,
                  ...pinned,
                ];
          final moreApps = pinned.isEmpty
              ? const <QuarkDrawerSection>[]
              : [
                  for (final section in allSections)
                    if (!apps.contains(section)) section,
                ];
          return SizedBox(
            height: 520,
            width: 304,
            child: QuarkDrawer(
              activeSection: QuarkDrawerSection.photos,
              hosts: const [
                HostItem(name: 'Home', address: 'quark.local'),
                HostItem(name: 'Cabin', address: 'cabin.local:8443'),
              ],
              activeHostIndex: 0,
              onSelectHost: (index) => log('QuarkDrawer.onSelectHost($index)'),
              apps: apps,
              moreApps: moreApps,
              moreAppsExpanded: showMore,
              onMoreAppsChanged: (open) {
                log('QuarkDrawer.onMoreAppsChanged($open)');
                setState(() => showMore = open);
              },
              manage: const [QuarkDrawerSection.settings],
              pinnedApps: pinned.toSet(),
              pinnableApps: pinned.isEmpty
                  ? pinnable
                  : {
                      for (final section in pinnable)
                        if (section != QuarkDrawerSection.photos ||
                            pinned.contains(section))
                          section,
                    },
              onPinChanged: (section, pin) {
                log('QuarkDrawer.onPinChanged(${section.name}, $pin)');
                setState(() {
                  if (pin) {
                    if (!pinned.contains(section)) {
                      pinned = [...pinned, section];
                    }
                  } else {
                    pinned = [
                      for (final s in pinned)
                        if (s != section) s,
                    ];
                  }
                });
              },
              onAppsReordered: (next) {
                log('QuarkDrawer.onAppsReordered(${next.first.name}, ...)');
                setState(() {
                  if (pinned.isEmpty) {
                    allSections = next;
                  } else {
                    pinned = [...next];
                  }
                });
              },
              onMoreAppsReordered: (next) {
                log('QuarkDrawer.onMoreAppsReordered(${next.first.name}, ...)');
                setState(() => allSections = [...apps, ...next]);
              },
              onSelect: (section) =>
                  log('QuarkDrawer.onSelect(${section.name})'),
              hasUnreadChat: true,
            ),
          );
        },
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkEdgeInset',
    group: 'Layout',
    // A phone's home indicator inset, so both the inset and the corner gutter
    // beside it show.
    build: (context, log) => FramedViewport(
      width: 360,
      height: 280,
      child: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.only(bottom: 34),
            viewPadding: const EdgeInsets.only(bottom: 34),
          ),
          child: Column(
            children: [
              const Expanded(
                child: Center(child: Text('Messages scroll here')),
              ),
              QuarkEdgeInset(
                child: QuarkMessageComposer(
                  hintText: 'Message #general',
                  permissions: ChatPermissionPreset.member.permissions,
                  onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkPageScaffold',
    group: 'Layout',
    build: (context, log) => FramedViewport(
      width: 480,
      height: 420,
      child: QuarkPageScaffold(
        title: 'Photos',
        icon: QuarkIcons.photo_library,
        onRefresh: () => log('QuarkPageScaffold.onRefresh'),
        drawer: QuarkDrawer(
          activeSection: QuarkDrawerSection.photos,
          apps: const [QuarkDrawerSection.files, QuarkDrawerSection.photos],
          onSelect: (section) => log('QuarkDrawer.onSelect(${section.name})'),
        ),
        bottomBar: PhotoSelectionBar(
          selectedCount: 3,
          onAddToAlbum: () => log('PhotoSelectionBar.onAddToAlbum'),
        ),
        body: const Center(child: Text('The page body goes here')),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkHelpButton',
    group: 'Layout',
    build: (context, log) => const Align(
      alignment: Alignment.centerLeft,
      child: QuarkHelpButton(
        key: ValueKey('gallery_help'),
        title: 'Unified and per-device views',
        topics: _galleryHelpTopics,
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkHelpDialog',
    group: 'Layout',
    build: (context, log) => QuarkHelpDialog(
      title: 'Unified and per-device views',
      icon: QuarkIcons.info_outline,
      topics: _galleryHelpTopics,
      onClose: () => log('QuarkHelpDialog.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkHandedness',
    group: 'Layout',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final leftHanded in const [false, true]) ...[
          Text(
            leftHanded
                ? 'left-handed: brand and drawer right, floating button left'
                : 'right-handed: the default, and what no scope gives',
          ),
          const SizedBox(height: 8),
          FramedViewport(
            width: 360,
            height: 320,
            child: QuarkHandedness(
              leftHanded: leftHanded,
              child: QuarkPageScaffold(
                title: 'Vault',
                icon: QuarkIcons.lock_outline,
                onRefresh: () => log('QuarkHandedness page refresh'),
                actions: [
                  QuarkBarIconButton(
                    icon: QuarkIcons.search,
                    tooltip: 'Search',
                    onPressed: () => log('QuarkHandedness page search'),
                  ),
                ],
                drawer: QuarkDrawer(
                  activeSection: QuarkDrawerSection.vault,
                  apps: const [
                    QuarkDrawerSection.files,
                    QuarkDrawerSection.vault,
                  ],
                  onSelect: (section) =>
                      log('QuarkDrawer.onSelect(${section.name})'),
                ),
                floatingActionButton: FloatingActionButton(
                  // Two pages on one route: without its own tag the pair
                  // would share the default hero.
                  heroTag: 'handedness_fab_$leftHanded',
                  tooltip: 'New entry',
                  onPressed: () => log('QuarkHandedness page create'),
                  child: const Icon(QuarkIcons.add),
                ),
                body: const Center(child: Text('The page body goes here')),
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBottomToolbar',
    group: 'Layout',
    build: (context, log) => Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        width: 360,
        child: QuarkBottomToolbar(
          items: [
            QuarkBottomToolbarItem(
              id: 'text',
              icon: QuarkIcons.text_box,
              label: 'Text',
              selected: true,
              onPressed: () => log('QuarkBottomToolbar(Text).onPressed'),
            ),
            QuarkBottomToolbarItem(
              id: 'shape',
              icon: QuarkIcons.shapes,
              label: 'Shape',
              menuChildren: [
                for (final shape in ['Rectangle', 'Oval', 'Star'])
                  MenuItemButton(
                    onPressed: () => log('QuarkBottomToolbar(Shape: $shape)'),
                    child: Text(shape),
                  ),
              ],
            ),
            QuarkBottomToolbarItem(
              id: 'layout',
              icon: QuarkIcons.slide_layout,
              label: 'Layout',
              onPressed: () => log('QuarkBottomToolbar(Layout).onPressed'),
            ),
            const QuarkBottomToolbarItem(
              id: 'undo',
              icon: QuarkIcons.undo,
              label: 'Undo',
            ),
          ],
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkEditorLayout',
    group: 'Layout',
    build: (context, log) => FramedViewport(
      width: 360,
      height: 520,
      child: QuarkEditorLayout(
        aspectRatio: 16 / 9,
        wide: const Center(child: Text('The wide layout goes here')),
        stageBuilder: (context, padding) => Padding(
          padding: padding,
          child: ColoredBox(
            color: QuarkTokens.of(context).primary,
            child: const Center(child: Text('Slide')),
          ),
        ),
        strip: const SizedBox(
          height: 70,
          child: Center(child: Text('Thumbnails')),
        ),
        toolbar: QuarkBottomToolbar(
          items: [
            QuarkBottomToolbarItem(
              id: 'text',
              icon: QuarkIcons.text_box,
              label: 'Text',
              onPressed: () => log('QuarkEditorLayout toolbar(Text)'),
            ),
            const QuarkBottomToolbarItem(
              id: 'undo',
              icon: QuarkIcons.undo,
              label: 'Undo',
            ),
          ],
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkMediaEditLayout',
    group: 'Layout',
    build: (context, log) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 16,
      children: [
        for (final sliders in const [1, 12])
          FramedViewport(
            width: 360,
            height: 520,
            child: QuarkMediaEditLayout(
              canvas: ColoredBox(
                color: QuarkTokens.of(context).primary,
                child: const Center(child: Text('Picture')),
              ),
              toolBar: sliders == 1
                  ? null
                  : Padding(
                      padding: const EdgeInsets.all(8),
                      child: QuarkSegmentedChoice<String>(
                        segments: const [
                          ButtonSegment(value: 'adjust', label: Text('Adjust')),
                          ButtonSegment(value: 'markup', label: Text('Markup')),
                        ],
                        selected: 'adjust',
                        onChanged: (tool) =>
                            log('QuarkMediaEditLayout tool: $tool'),
                      ),
                    ),
              controls: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < sliders; i++)
                    Slider(
                      value: 0.5,
                      onChanged: (v) =>
                          log('QuarkMediaEditLayout slider $i: $v'),
                    ),
                ],
              ),
              finishBar: PhotoEditFinishBar(
                hasChanges: true,
                onCancel: () => log('QuarkMediaEditLayout.onCancel'),
                onSaveCopy: () => log('QuarkMediaEditLayout.onSaveCopy'),
                onSave: () => log('QuarkMediaEditLayout.onSave'),
              ),
            ),
          ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkEditorScaffold',
    group: 'Layout',
    build: (context, log) => FramedViewport(
      width: 360,
      height: 320,
      child: QuarkEditorScaffold(
        title: 'Quarterly review',
        subtitle: 'Slide 1 of 4 · Saved',
        onBack: () => log('QuarkEditorScaffold.onBack'),
        actions: [
          QuarkBarIconButton(
            icon: QuarkIcons.undo,
            tooltip: 'Undo',
            onPressed: () => log('QuarkEditorScaffold(Undo)'),
          ),
        ],
        compactActions: [
          QuarkBarChip(
            icon: QuarkIcons.play_arrow,
            label: 'Present',
            onPressed: () => log('QuarkEditorScaffold(Present)'),
          ),
          QuarkBarMenuButton(
            icon: QuarkIcons.more_vert,
            tooltip: 'More',
            menuChildren: [
              MenuItemButton(
                onPressed: () => log('QuarkEditorScaffold(More: Redo)'),
                child: const Text('Redo'),
              ),
            ],
          ),
        ],
        body: const Center(child: Text('The editor goes here')),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkSplitView',
    group: 'Layout',
    build: (context, log) => SplitViewDemo(log: log),
  ),
  GalleryEntry(
    name: 'QuarkResizablePane',
    group: 'Layout',
    build: (context, log) => ResizablePaneDemo(log: log),
  ),
  GalleryEntry(
    name: 'QuarkSection',
    group: 'Layout',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkSection(
          title: 'Backend hosts',
          actions: [
            IconButton(
              icon: const Icon(Icons.add),
              tooltip: 'Add a host',
              onPressed: () => log('QuarkSection action: add a host'),
            ),
          ],
          child: const Card(
            child: ListTile(title: Text('https://quark.local')),
          ),
        ),
        const SizedBox(height: 24),
        const QuarkSection(
          title: 'Software Bill of Materials',
          icon: Icons.info_outline,
          child: Card(child: ListTile(title: Text('142 packages'))),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkSheet',
    group: 'Layout',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilledButton(
          onPressed: () async {
            await showQuarkSheet<void>(
              context,
              title: 'Members',
              builder: (_) => Column(
                children: [
                  for (var i = 1; i <= 30; i++)
                    ListTile(title: Text('Member $i')),
                ],
              ),
            );
            log('showQuarkSheet closed');
          },
          child: const Text('Open as a modal sheet'),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: 360,
          height: 400,
          child: Material(
            color: QuarkTokens.of(context).card,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: QuarkSheet(
                title: 'Drawn in place',
                onClose: () => log('QuarkSheet.onClose'),
                child: const Text('Content scrolls under the header.'),
              ),
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkToolbar',
    group: 'Layout',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Stays one row high and scrolls sideways'),
        const SizedBox(height: 8),
        FramedViewport(
          width: 360,
          height: 72,
          child: QuarkToolbar(
            actions: [
              for (final label in const [
                'Select all',
                'Download',
                'Move to folder',
                'Delete',
              ])
                FilledButton(
                  onPressed: () => log('QuarkToolbar action: $label'),
                  child: Text(label),
                ),
            ],
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkToolbarScroller',
    group: 'Layout',
    build: (context, log) {
      final scroller = QuarkToolbarScroller(
        child: Row(
          children: [
            for (final label in const [
              'Bold',
              'Italic',
              'Underline',
              'Strikethrough',
              'Heading',
              'Quote',
              'Code block',
            ])
              TextButton(
                onPressed: () => log('QuarkToolbarScroller action: $label'),
                child: Text(label),
              ),
          ],
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Drag, wheel, or click a chevron (shown with a mouse)'),
          const SizedBox(height: 8),
          FramedViewport(width: 360, height: 72, child: scroller),
          const SizedBox(height: 24),
          const Text('Reduced motion: a chevron jumps instead of sliding'),
          const SizedBox(height: 8),
          FramedViewport(
            width: 360,
            height: 72,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: scroller,
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'RefreshIconButton',
    group: 'Layout',
    build: (context, log) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        RefreshIconButton(
          isRefreshing: false,
          onPressed: () => log('RefreshIconButton.onPressed'),
        ),
        const RefreshIconButton(isRefreshing: true, onPressed: null),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ThemeToggleButton',
    group: 'Layout',
    build: (context, log) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final mode in ThemeMode.values)
          ThemeToggleButton(
            mode: mode,
            onChanged: (next) => log('ThemeToggleButton: $mode -> $next'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'WelcomeCard',
    group: 'Layout',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        WelcomeCard(
          headline: 'Welcome, ada',
          message: 'Start by adding something.',
          actions: [
            QuarkBarChip(
              icon: QuarkIcons.upload_rounded,
              label: 'Upload',
              keepLabel: true,
              onPressed: () => log('WelcomeCard action: Upload'),
            ),
            QuarkBarChip(
              icon: QuarkIcons.create_new_folder_outlined,
              label: 'New folder',
              keepLabel: true,
              onPressed: () => log('WelcomeCard action: New folder'),
            ),
          ],
          onDismiss: () => log('WelcomeCard.onDismiss'),
        ),
        WelcomeCard(
          headline: 'Welcome back, ada',
          onDismiss: () => log('WelcomeCard.onDismiss'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkTabView',
    group: 'Layout',
    build: (context, log) => SizedBox(
      height: 320,
      child: QuarkTabView(
        tabs: [
          QuarkTab(
            label: 'Accounts',
            child: ListView(
              children: const [
                ListTile(title: Text('ada')),
                ListTile(title: Text('bob')),
              ],
            ),
          ),
          QuarkTab(
            label: 'Groups',
            child: ListView(
              children: const [
                ListTile(title: Text('everyone')),
                ListTile(title: Text('Family')),
              ],
            ),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkTabView (controlled)',
    group: 'Layout',
    // The caller holds the tab, the way a page whose tabs have URLs does
    // (#2349). Five tabs, so a narrow window shows the bar scrolling. Both
    // views share the selection: picking a tab in one moves the other from
    // outside, and the lower one, under reduced motion, switches without
    // sliding.
    build: (context, log) {
      var selected = 0;
      const labels = [
        'General',
        'Account',
        'Storage',
        'Notifications',
        'About',
      ];
      return StatefulBuilder(
        builder: (context, setState) {
          final view = QuarkTabView(
            selectedIndex: selected,
            onTabSelected: (index) {
              log('QuarkTabView: onTabSelected($index)');
              setState(() => selected = index);
            },
            tabs: [
              for (final label in labels)
                QuarkTab(
                  label: label,
                  child: Center(child: Text(label)),
                ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: 200, child: view),
              const SizedBox(height: 16),
              const Text('Reduced motion'),
              SizedBox(
                height: 200,
                child: MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(disableAnimations: true),
                  child: view,
                ),
              ),
            ],
          );
        },
      );
    },
  ),

  GalleryEntry(
    name: 'QuarkCodeViewer',
    group: 'Code',
    // The entry holds what a page's controller would: the lines loaded so
    // far, the query and its hits, and whether lines wrap. Scrolling to the
    // end loads three more parts, then the file is whole.
    build: (context, log) {
      var lines = _galleryCodeLines;
      var wrap = false;
      var query = '';
      var matches = const <CodeSearchMatch>[];
      int? active;
      var parts = 1;
      return StatefulBuilder(
        builder: (context, setState) {
          void step(int by) {
            if (matches.isEmpty) return;
            setState(() {
              active = ((active ?? (by > 0 ? -1 : 0)) + by) % matches.length;
            });
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              SizedBox(
                height: 360,
                child: QuarkCodeViewer(
                  lines: lines,
                  language: codeLanguageFor('counter.dart'),
                  wrap: wrap,
                  onWrapChanged: (value) {
                    log('QuarkCodeViewer.onWrapChanged($value)');
                    setState(() => wrap = value);
                  },
                  searchQuery: query,
                  onSearchChanged: (value) {
                    log('QuarkCodeViewer.onSearchChanged("$value")');
                    setState(() {
                      query = value;
                      matches = findCodeMatches(lines, value);
                      active = matches.isEmpty ? null : 0;
                    });
                  },
                  matches: matches,
                  activeMatch: active,
                  onNextMatch: () {
                    log('QuarkCodeViewer.onNextMatch');
                    step(1);
                  },
                  onPreviousMatch: () {
                    log('QuarkCodeViewer.onPreviousMatch');
                    step(-1);
                  },
                  hasMore: parts < 4,
                  onLoadMore: () {
                    log('QuarkCodeViewer.onLoadMore');
                    setState(() {
                      lines = [
                        ...lines,
                        for (var i = 0; i < 40; i++)
                          '// Part ${parts + 1}, line ${i + 1}.',
                      ];
                      parts++;
                      matches = findCodeMatches(lines, query);
                    });
                  },
                  statusLabel: 'Showing $parts of 4 parts',
                ),
              ),
              const Text('JSON, with the next part failing to load'),
              SizedBox(
                height: 260,
                child: QuarkCodeViewer(
                  lines: _galleryJsonLines,
                  language: CodeLanguage.json,
                  wrap: true,
                  hasMore: true,
                  loadMoreError: "Couldn't load more of the file.",
                  onLoadMore: () => log('QuarkCodeViewer.onLoadMore (retry)'),
                  statusLabel: 'Showing 256 KB of 1.2 GB',
                ),
              ),
              const Text('Loading'),
              const SizedBox(
                height: 160,
                child: QuarkCodeViewer(lines: [], isLoading: true),
              ),
              const Text('Failed to load'),
              SizedBox(
                height: 260,
                child: QuarkCodeViewer(
                  lines: const [],
                  error: "Couldn't load the file.",
                  onRetry: () => log('QuarkCodeViewer.onRetry'),
                ),
              ),
              const Text('Empty'),
              const SizedBox(height: 220, child: QuarkCodeViewer(lines: [])),
            ],
          );
        },
      );
    },
  ),

  GalleryEntry(
    name: 'QuarkMarkdownView',
    group: 'Markdown',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        SizedBox(
          height: 480,
          child: QuarkMarkdownView(
            document: _galleryMarkdown,
            onLinkTap: (href) => log('QuarkMarkdownView.onLinkTap($href)'),
            statusLabel: 'Showing the first 1 MB of 5 MB',
          ),
        ),
        const Text('Images from the caller, links inert'),
        SizedBox(
          height: 200,
          child: QuarkMarkdownView(
            document: _galleryMarkdownImage,
            imageBuilder: (context, src, alt) {
              log('QuarkMarkdownView.imageBuilder($src, $alt)');
              return Tooltip(
                message: alt,
                child: const Icon(QuarkIcons.image_outlined, size: 48),
              );
            },
          ),
        ),
        const Text('Code blocks from the caller: a mermaid diagram'),
        SizedBox(
          height: 260,
          child: QuarkMarkdownView(
            document: _galleryMarkdownDiagram,
            codeBlockBuilder: (context, language, code, fallback) {
              log('QuarkMarkdownView.codeBlockBuilder($language)');
              if (language != 'mermaid') return fallback;
              final quark = QuarkTokens.of(context);
              return DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: quark.border),
                  borderRadius: BorderRadius.circular(quark.radiusMd),
                ),
                child: const SizedBox(
                  height: 120,
                  child: Center(child: Icon(QuarkIcons.insert_chart, size: 48)),
                ),
              );
            },
          ),
        ),
        const Text('Loading'),
        const SizedBox(
          height: 160,
          child: QuarkMarkdownView(
            document: QuarkMarkdownDocument.empty(),
            isLoading: true,
          ),
        ),
        const Text('Failed to load'),
        SizedBox(
          height: 260,
          child: QuarkMarkdownView(
            document: const QuarkMarkdownDocument.empty(),
            error: "Couldn't load the file.",
            onRetry: () => log('QuarkMarkdownView.onRetry'),
          ),
        ),
        const Text('Empty'),
        const SizedBox(
          height: 220,
          child: QuarkMarkdownView(document: QuarkMarkdownDocument.empty()),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkDocumentView',
    group: 'Documents',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        SizedBox(
          height: 620,
          child: QuarkDocumentView(
            document: _galleryDocument,
            onLinkTap: (href) => log('QuarkDocumentView.onLinkTap($href)'),
            imageBuilder: (context, image) {
              log('QuarkDocumentView.imageBuilder(${image.part})');
              return DecoratedBox(
                decoration: BoxDecoration(
                  color: QuarkTokens.of(context).card,
                  borderRadius: BorderRadius.circular(
                    QuarkTokens.of(context).radiusMd,
                  ),
                ),
                child: const Center(
                  child: Icon(QuarkIcons.image_outlined, size: 64),
                ),
              );
            },
          ),
        ),
        const Text('Loading'),
        const SizedBox(
          height: 160,
          child: QuarkDocumentView(
            document: QuarkDocument.empty(),
            isLoading: true,
          ),
        ),
        const Text('Failed to load'),
        SizedBox(
          height: 260,
          child: QuarkDocumentView(
            document: const QuarkDocument.empty(),
            error: "Couldn't open the document.",
            onRetry: () => log('QuarkDocumentView.onRetry'),
          ),
        ),
        const Text('Empty'),
        const SizedBox(
          height: 220,
          child: QuarkDocumentView(document: QuarkDocument.empty()),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkPresentationView',
    group: 'Documents',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        SizedBox(
          height: 520,
          child: QuarkPresentationView(
            slideCount: 3,
            currentIndex: 0,
            speakerNotes: 'Introduce the team and share the plan for the year.',
            notesOpen: true,
            warningCount: 2,
            onDismissWarnings: () =>
                log('QuarkPresentationView.onDismissWarnings'),
            onToggleNotes: () => log('QuarkPresentationView.onToggleNotes'),
            onSelectSlide: (i) =>
                log('QuarkPresentationView.onSelectSlide($i)'),
            slideBuilder: (context, index) => ColoredBox(
              color: QuarkTokens.of(context).card,
              child: Center(
                child: Text(
                  'Slide ${index + 1}',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
              ),
            ),
          ),
        ),
        const Text('Loading'),
        SizedBox(
          height: 160,
          child: QuarkPresentationView(
            slideCount: 0,
            currentIndex: 0,
            isLoading: true,
            slideBuilder: (_, _) => const SizedBox.shrink(),
          ),
        ),
        const Text('Failed to load'),
        SizedBox(
          height: 260,
          child: QuarkPresentationView(
            slideCount: 0,
            currentIndex: 0,
            error: "Couldn't open the presentation.",
            onRetry: () => log('QuarkPresentationView.onRetry'),
            slideBuilder: (_, _) => const SizedBox.shrink(),
          ),
        ),
        const Text('Empty'),
        SizedBox(
          height: 220,
          child: QuarkPresentationView(
            slideCount: 0,
            currentIndex: 0,
            slideBuilder: (_, _) => const SizedBox.shrink(),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookView',
    group: 'Books',
    // Three fake chapters that load as the view asks for them, with knobs
    // for the reader's style. Locators and taps go to the event panel.
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        BookViewDemo(log: log),
        const Text('Paged (reduced motion)'),
        SizedBox(
          height: 320,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: QuarkBookView(
              chapterCount: 1,
              showPageControls: true,
              chapterBuilder: (_) => BookChapterLoaded([
                const QuarkDocumentHeading(
                  level: 1,
                  runs: [QuarkDocumentRun(text: 'Reduced motion')],
                  characters: 14,
                ),
                for (var n = 1; n <= 10; n++)
                  QuarkDocumentParagraph(
                    runs: [
                      QuarkDocumentRun(
                        text:
                            'Paragraph $n. With reduced motion on, turning '
                            'pages switches straight to the next page without '
                            'sliding.',
                      ),
                    ],
                    characters: 96,
                  ),
              ]),
              onLocatorChanged: (locator) =>
                  log('QuarkBookView.reducedMotion.onLocatorChanged($locator)'),
            ),
          ),
        ),
        const Text('A chapter that failed to load'),
        SizedBox(
          height: 260,
          child: QuarkBookView(
            chapterCount: 1,
            chapterBuilder: (_) =>
                const BookChapterFailed("Couldn't load this chapter."),
            onRetryChapter: (chapter) =>
                log('QuarkBookView.onRetryChapter($chapter)'),
          ),
        ),
        const Text('Loading'),
        SizedBox(
          height: 160,
          child: QuarkBookView(
            chapterCount: 0,
            chapterBuilder: (_) => const BookChapterLoading(),
            isLoading: true,
          ),
        ),
        const Text('Failed to open'),
        SizedBox(
          height: 260,
          child: QuarkBookView(
            chapterCount: 0,
            chapterBuilder: (_) => const BookChapterLoading(),
            error: "Couldn't open the book.",
            onRetry: () => log('QuarkBookView.onRetry'),
          ),
        ),
        const Text('Empty'),
        SizedBox(
          height: 220,
          child: QuarkBookView(
            chapterCount: 0,
            chapterBuilder: (_) => const BookChapterLoading(),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookSelectionMenu',
    group: 'Books',
    // Floating selection menu rendered inline and anchored beside a
    // highlighted passage under the active theme.
    build: (context, log) {
      List<BookSelectionAction> actions(String variant) => [
        BookSelectionAction(
          id: 'copy',
          label: 'Copy',
          icon: QuarkIcons.content_copy,
          onPressed: () => log('QuarkBookSelectionMenu($variant).copy'),
        ),
        BookSelectionAction(
          id: 'search_web',
          label: 'Search the web',
          icon: QuarkIcons.search,
          onPressed: () => log('QuarkBookSelectionMenu($variant).search_web'),
        ),
        BookSelectionAction(
          id: 'share',
          label: 'Share',
          icon: QuarkIcons.share_outlined,
          onPressed: () => log('QuarkBookSelectionMenu($variant).share'),
        ),
      ];
      final tokens = QuarkTokens.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          QuarkBookSelectionMenu(actions: actions('inline')),
          SizedBox(
            height: 180,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.background,
                border: Border.all(color: tokens.border),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: 24,
                    top: 100,
                    width: 140,
                    height: 28,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: tokens.primary.withValues(alpha: 0.25),
                      ),
                      child: Center(
                        child: Text(
                          'Selected passage',
                          style: TextStyle(color: tokens.foreground),
                        ),
                      ),
                    ),
                  ),
                  QuarkBookSelectionMenu(
                    selectionRect: const Rect.fromLTWH(24, 100, 140, 28),
                    actions: actions('anchored'),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookHighlightMenu',
    group: 'Books',
    // Floating highlight edit menu rendered inline and anchored beside a
    // highlighted passage under the active theme.
    build: (context, log) {
      final tokens = QuarkTokens.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          QuarkBookHighlightMenu(
            selectedColor: BookHighlightColor.yellow,
            onColorSelected: (c) =>
                log('QuarkBookHighlightMenu(inline).color(${c.name})'),
            onNote: () => log('QuarkBookHighlightMenu(inline).note'),
            onCopy: () => log('QuarkBookHighlightMenu(inline).copy'),
            onRemove: () => log('QuarkBookHighlightMenu(inline).remove'),
          ),
          SizedBox(
            height: 200,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.background,
                border: Border.all(color: tokens.border),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: 24,
                    top: 130,
                    width: 160,
                    height: 28,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: tokens.primary.withValues(alpha: 0.25),
                      ),
                      child: Center(
                        child: Text(
                          'Highlighted passage',
                          style: TextStyle(color: tokens.foreground),
                        ),
                      ),
                    ),
                  ),
                  QuarkBookHighlightMenu(
                    selectedColor: BookHighlightColor.green,
                    hasNote: true,
                    anchorRect: const Rect.fromLTWH(24, 130, 160, 28),
                    onColorSelected: (c) => log(
                      'QuarkBookHighlightMenu(anchored).color(${c.name})',
                    ),
                    onNote: () => log('QuarkBookHighlightMenu(anchored).note'),
                    onCopy: () => log('QuarkBookHighlightMenu(anchored).copy'),
                    onRemove: () =>
                        log('QuarkBookHighlightMenu(anchored).remove'),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookNoteDialog',
    group: 'Books',
    // Dialog for adding or editing a note on a highlighted passage.
    build: (context, log) => QuarkBookNoteDialog(
      excerpt:
          'Call me Ishmael. Some years ago, never mind how long precisely.',
      initialNote: 'Opening line of the novel.',
      highlightColor: BookHighlightColor.yellow,
      onSave: (note) => log('QuarkBookNoteDialog.save($note)'),
      onCancel: () => log('QuarkBookNoteDialog.cancel'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkComicView',
    group: 'Books',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        ComicViewDemo(log: log),
        const Text('Loading'),
        SizedBox(
          height: 160,
          child: QuarkComicView(
            pageCount: 0,
            isLoading: true,
            pageBuilder: (_, _) => const SizedBox.shrink(),
          ),
        ),
        const Text('Failed to open'),
        SizedBox(
          height: 220,
          child: QuarkComicView(
            pageCount: 0,
            error: "Couldn't open the comic.",
            onRetry: () => log('QuarkComicView.onRetry'),
            pageBuilder: (_, _) => const SizedBox.shrink(),
          ),
        ),
        const Text('Reduced motion'),
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: SizedBox(
            height: 200,
            child: QuarkComicView(
              pageCount: 2,
              pageBuilder: (context, page) =>
                  Center(child: Text('Still page ${page + 1}')),
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookTapRegion',
    group: 'Books',
    // Tap the middle third of the page to log a center tap; the sides and
    // the text's own selection are left alone.
    build: (context, log) => SizedBox(
      height: 220,
      child: QuarkBookTapRegion(
        onCenterTap: () => log('QuarkBookTapRegion.onCenterTap'),
        child: QuarkBookView(
          chapterCount: 1,
          chapterBuilder: (_) => const BookChapterLoaded([
            QuarkDocumentParagraph(
              runs: [
                QuarkDocumentRun(
                  text:
                      'Tap the middle of this page to show or hide the '
                      'bars. The left and right thirds are kept for '
                      'turning pages.',
                ),
              ],
              characters: 100,
            ),
          ]),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderSettingsSheet',
    group: 'Books',
    // A side panel at this width; narrow the window under 600 to see the
    // phone's bottom sheet, which never takes more than half the height.
    build: (context, log) => SizedBox(
      height: 480,
      child: QuarkReaderSettingsSheet(
        isOpen: true,
        page: const Center(child: Text('The page of the book')),
        sections: [
          QuarkReaderStylesSection(
            styles: [
              BookReaderStyleItem(
                id: 'standard',
                name: 'Standard',
                previewFaces: [
                  (QuarkTokens.light.background, QuarkTokens.light.foreground),
                  (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
                ],
                isBuiltIn: true,
              ),
              BookReaderStyleItem(
                id: 'night',
                name: 'Night',
                previewFaces: const [(Color(0xFF000000), Color(0xFFC8A97E))],
                isBuiltIn: true,
              ),
              BookReaderStyleItem(
                id: 'evening',
                name: 'Evening',
                previewFaces: [
                  (
                    QuarkReaderPalettes.standard.sepia.page,
                    QuarkReaderPalettes.standard.sepia.text,
                  ),
                ],
              ),
            ],
            selectedId: 'evening',
            isEdited: true,
            onSelect: (id) => log('style selected $id'),
            onSaveAsStyle: () => log('save as style'),
            onUpdateSelected: () => log('update style'),
            onRename: (id) => log('rename style $id'),
            onDelete: (id) => log('delete style $id'),
          ),
          QuarkReaderTextSizeControl(
            step: 3,
            stepCount: 13,
            onChanged: (step) => log('text size step $step'),
          ),
          QuarkReaderBoldnessControl(
            weights: const [
              FontWeight.w400,
              FontWeight.w500,
              FontWeight.w600,
              FontWeight.w700,
            ],
            selected: 0,
            onChanged: (step) => log('boldness step $step'),
          ),
          QuarkReaderLayoutSection(
            lineSpacingStep: 2,
            lineSpacingCount: 5,
            onLineSpacingChanged: (step) => log('line spacing step $step'),
            marginStep: 2,
            marginCount: 5,
            onMarginChanged: (step) => log('margin step $step'),
            paragraphStyle: BookParagraphStyle.gap,
            onParagraphStyleChanged: (style) =>
                log('paragraph style ${style.name}'),
            textAlign: BookTextAlign.left,
            onTextAlignChanged: (align) => log('text align ${align.name}'),
            letterSpacings: const [0, 0.5, 1.2, 2.4],
            letterSpacingStep: 0,
            onLetterSpacingChanged: (step) => log('letter spacing step $step'),
            wordSpacings: const [0, 1.5, 3.5, 6.0],
            wordSpacingStep: 0,
            onWordSpacingChanged: (step) => log('word spacing step $step'),
          ),
          QuarkReaderPageColorControl(
            palettes: QuarkReaderPalettes.of(context).all,
            selected: 'sepia',
            onChanged: (id) => log('page color $id'),
            customPage: QuarkReaderPalette.defaultCustomPage,
            customText: QuarkReaderPalette.defaultCustomText,
            onCustomPageChanged: (color) => log('custom page $color'),
            onCustomTextChanged: (color) => log('custom text $color'),
            dimPictures: true,
            onDimPicturesChanged: (value) => log('dim pictures $value'),
          ),
          QuarkReaderProgressControl(
            selected: BookProgressDisplay.page,
            onChanged: (display) => log('progress ${display.name}'),
          ),
          QuarkReaderPageTurningControl(
            active: false,
            stopAtChapterEnd: false,
            wordsPerMinute: 250,
            onToggleAutoAdvance: () => log('page turning toggle'),
            onStopAtChapterEndChanged: (stop) =>
                log('stop at chapter end $stop'),
          ),
          QuarkReaderComfortControl(
            settings: const ReadingRulerSettings(enabled: true),
            palette: QuarkReaderPalettes.of(context).sepia,
            onChanged: (ruler) => log('reading ruler ${ruler.style.name}'),
          ),
        ],
        onShowTips: () => log('QuarkReaderSettingsSheet.onShowTips'),
        onReset: () => log('QuarkReaderSettingsSheet.onReset'),
        onClose: () => log('QuarkReaderSettingsSheet.onClose'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderTips',
    group: 'Books',
    // Standard, left-handed, forward-anywhere, custom PDF areas, and the
    // reduced-motion variant (no fade). Tap any preview to fire onDismiss.
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        for (final (label, layout) in const [
          ('Standard', ReaderTapLayout.standard),
          ('Left-handed', ReaderTapLayout.leftHanded),
          ('Forward anywhere', ReaderTapLayout.forwardAnywhere),
        ]) ...[
          Text(label),
          SizedBox(
            height: 360,
            child: Stack(
              children: [
                const Positioned.fill(
                  child: Center(child: Text('The page of the book')),
                ),
                Positioned.fill(
                  child: QuarkReaderTips(
                    tapLayout: layout,
                    onDismiss: () => log('QuarkReaderTips.onDismiss ($label)'),
                  ),
                ),
              ],
            ),
          ),
        ],
        const Text('PDF areas (no Aa button)'),
        SizedBox(
          height: 320,
          child: Stack(
            children: [
              const Positioned.fill(child: Center(child: Text('The PDF page'))),
              Positioned.fill(
                child: QuarkReaderTips(
                  showAppearanceCallout: false,
                  areas: const [
                    ReaderTipArea(
                      id: 'scroll',
                      regionLabel: 'Page',
                      label: 'Scroll to turn pages, or pinch to zoom',
                      icon: QuarkIcons.arrow_downward_rounded,
                      flex: 2,
                    ),
                    ReaderTipArea(
                      id: 'jump',
                      regionLabel: 'Right edge',
                      label: 'Drag here to jump to a page',
                      icon: QuarkIcons.arrow_upward_rounded,
                    ),
                  ],
                  onDismiss: () => log('QuarkReaderTips.onDismiss (PDF)'),
                ),
              ),
            ],
          ),
        ),
        const Text('Reduced motion'),
        SizedBox(
          height: 360,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: QuarkReaderTips(
              onDismiss: () =>
                  log('QuarkReaderTips.onDismiss (reduced motion)'),
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderPanel',
    group: 'Books',
    // The layout under both reader panels: a side panel at this width, a
    // bottom sheet under 600 wide.
    build: (context, log) => SizedBox(
      height: 420,
      child: QuarkReaderPanel(
        isOpen: true,
        page: const Center(child: Text('The page of the book')),
        title: 'A reader panel',
        onClose: () => log('QuarkReaderPanel.onClose'),
        child: const Padding(
          padding: EdgeInsets.all(16),
          child: Text('Whatever the panel holds goes here.'),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookContents',
    group: 'Books',
    // The reader is in chapter 3, so "Black Dog" is marked. Narrow the
    // window under 600 to see the phone's bottom sheet.
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        SizedBox(
          height: 480,
          child: QuarkBookContents(
            isOpen: true,
            page: const Center(child: Text('The page of the book')),
            entries: _galleryContents,
            currentChapter: 3,
            onSelect: (entry) =>
                log('QuarkBookContents.onSelect ${entry.title}'),
            onClose: () => log('QuarkBookContents.onClose'),
          ),
        ),
        const Text('A book without contents'),
        SizedBox(
          height: 200,
          child: QuarkBookContents(
            isOpen: true,
            page: const Center(child: Text('The page of the book')),
            entries: const [],
            currentChapter: 0,
            onSelect: (entry) => log('QuarkBookContents.onSelect'),
            onClose: () => log('QuarkBookContents.onClose'),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookPageThumbnails',
    group: 'Books',
    build: (context, log) => SizedBox(
      width: 360,
      height: 440,
      child: QuarkBookPageThumbnails(
        pageCount: 12,
        currentPage: 3,
        thumbnailBuilder: (context, pageNumber) => Center(
          child: Text(
            'Page $pageNumber',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        onSelectPage: (page) =>
            log('QuarkBookPageThumbnails.onSelectPage $page'),
        onGoToPage: (page) => log('QuarkBookPageThumbnails.onGoToPage $page'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookSearchResults',
    group: 'Books',
    // Results grouped under their chapter titles, plus the closed match-stepper
    // bar and no-matches state. Narrow the window under 600 to see the phone's
    // bottom sheet.
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        SizedBox(
          height: 440,
          child: QuarkBookSearchResults(
            isOpen: true,
            page: const Center(child: Text('The page of the book')),
            query: 'treasure',
            results: _gallerySearchHits,
            hasSearched: true,
            hasMore: true,
            activeIndex: 1,
            onQueryChanged: (q) => log('QuarkBookSearchResults.query "$q"'),
            onSelect: (index) => log('QuarkBookSearchResults.onSelect $index'),
            onLoadMore: () => log('QuarkBookSearchResults.onLoadMore'),
            onClose: () => log('QuarkBookSearchResults.onClose'),
          ),
        ),
        const Text('Stepping through matches with the panel closed'),
        SizedBox(
          height: 160,
          child: QuarkBookSearchResults(
            isOpen: false,
            page: const Center(child: Text('Highlighted match on the page')),
            query: 'treasure',
            results: _gallerySearchHits,
            hasSearched: true,
            activeIndex: 1,
            onQueryChanged: (q) => log('QuarkBookSearchResults.query "$q"'),
            onSelect: (index) => log('QuarkBookSearchResults.onSelect $index'),
            onClose: () => log('QuarkBookSearchResults.onClose'),
            onPrevious: () => log('QuarkBookSearchResults.onPrevious'),
            onNext: () => log('QuarkBookSearchResults.onNext'),
            onReopen: () => log('QuarkBookSearchResults.onReopen'),
            onDismissSearch: () => log('QuarkBookSearchResults.onDismiss'),
          ),
        ),
        const Text('No matches'),
        SizedBox(
          height: 200,
          child: QuarkBookSearchResults(
            isOpen: true,
            page: const Center(child: Text('The page of the book')),
            query: 'telegraph',
            results: const [],
            hasSearched: true,
            onQueryChanged: (q) => log('QuarkBookSearchResults.query "$q"'),
            onSelect: (index) => log('QuarkBookSearchResults.onSelect $index'),
            onClose: () => log('QuarkBookSearchResults.onClose'),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookNotebook',
    group: 'Books',
    // Narrow the window under 600 to see the phone's bottom sheet.
    build: (context, log) {
      var filter = BookNotebookFilter.all;
      return StatefulBuilder(
        builder: (context, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            SizedBox(
              height: 520,
              child: QuarkBookNotebook(
                isOpen: true,
                page: const Center(child: Text('The page of the book')),
                entries: _galleryNotebookEntries,
                filter: filter,
                onFilterChanged: (next) {
                  setState(() => filter = next);
                  log('QuarkBookNotebook.filter(${next.name})');
                },
                onSelect: (entry) =>
                    log('QuarkBookNotebook.onSelect(${entry.id})'),
                onRemove: (entry) =>
                    log('QuarkBookNotebook.onRemove(${entry.id})'),
                onEditNote: (entry, note) =>
                    log('QuarkBookNotebook.onEditNote(${entry.id}, $note)'),
                onClose: () => log('QuarkBookNotebook.onClose'),
                onCopyAll: () => log('QuarkBookNotebook.onCopyAll'),
                onSaveToFile: () => log('QuarkBookNotebook.onSaveToFile'),
              ),
            ),
            const Text('Empty notebook'),
            SizedBox(
              height: 360,
              child: QuarkBookNotebook(
                isOpen: true,
                page: const Center(child: Text('The page of the book')),
                entries: const [],
                filter: BookNotebookFilter.all,
                onFilterChanged: (next) =>
                    log('QuarkBookNotebook(empty).filter(${next.name})'),
                onSelect: (_) {},
                onRemove: (_) {},
                onEditNote: (_, _) {},
                onClose: () => log('QuarkBookNotebook(empty).onClose'),
                onCopyAll: () => log('QuarkBookNotebook(empty).onCopyAll'),
                onSaveToFile: () =>
                    log('QuarkBookNotebook(empty).onSaveToFile'),
              ),
            ),
          ],
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookScrubber',
    group: 'Books',
    // Drag the thumb to see the label follow; letting go, a tap on the
    // track, and the chapter buttons go to the event panel.
    build: (context, log) => QuarkBookScrubber(
      progress: 0.43,
      chapterStarts: const [0, 0.1, 0.3, 0.45, 0.7, 0.85],
      chapterNames: const [
        'Beginning',
        'The Old Sea-dog',
        'Black Dog',
        'The Black Spot',
        'The Sea-chest',
        'The Last of the Blind Man',
      ],
      onSeek: (fraction) =>
          log('QuarkBookScrubber.onSeek ${fraction.toStringAsFixed(2)}'),
      onChapterSelected: (chapter) =>
          log('QuarkBookScrubber.onChapterSelected $chapter'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookScrubber (PDF pages)',
    group: 'Books',
    build: (context, log) => QuarkBookScrubber(
      progress: 11 / 40,
      chapterStarts: [for (var i = 0; i < 40; i++) i / 40],
      chapterNames: [for (var i = 1; i <= 40; i++) 'Page $i'],
      stepNoun: 'page',
      showTicks: false,
      onSeek: (fraction) =>
          log('QuarkBookScrubber.onSeek ${fraction.toStringAsFixed(2)}'),
      onChapterSelected: (page) =>
          log('QuarkBookScrubber.onChapterSelected $page'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookBackChip',
    group: 'Books',
    build: (context, log) => Center(
      child: QuarkBookBackChip(
        label: 'Back to The Old Sea-dog',
        onBack: () => log('QuarkBookBackChip.onBack'),
        onDismiss: () => log('QuarkBookBackChip.onDismiss'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookLookupSheet',
    group: 'Books',
    build: (context, log) => SizedBox(
      height: 520,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: QuarkBookLookupSheet(
          query: 'running',
          word: 'run',
          matchedFrom: 'running',
          ipa: '/ɹʌn/',
          languageName: 'English',
          activeLanguageCode: 'en',
          languages: const [
            BookLookupLanguageOption(code: 'en', label: 'EN'),
            BookLookupLanguageOption(code: 'es', label: 'ES'),
          ],
          entries: const [
            BookLookupEntryItem(
              pos: 'verb',
              senses: [
                BookLookupSenseItem(
                  gloss: 'To move swiftly on foot, faster than a walk.',
                  example: 'He ran across the deck before the squall struck.',
                  synonyms: ['sprint', 'dash'],
                ),
                BookLookupSenseItem(
                  gloss: 'To operate or function, as a machine or program.',
                ),
                BookLookupSenseItem(
                  gloss: 'To manage or direct an organization or activity.',
                ),
                BookLookupSenseItem(
                  gloss: 'To extend or continue in a given direction.',
                ),
              ],
            ),
          ],
          attribution: const BookLookupAttributionItem(
            source: 'Wiktionary',
            license: 'CC-BY-SA 4.0',
          ),
          onClose: () => log('QuarkBookLookupSheet.onClose'),
          onToggleExpanded: () => log('QuarkBookLookupSheet.onToggleExpanded'),
          onSelectLanguage: (code) =>
              log('QuarkBookLookupSheet.onSelectLanguage($code)'),
          onSearchInBook: () => log('QuarkBookLookupSheet.onSearchInBook'),
          onSearchWeb: () => log('QuarkBookLookupSheet.onSearchWeb'),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookNoteSheet',
    group: 'Books',
    build: (context, log) => SizedBox(
      height: 440,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: QuarkBookNoteSheet(
          blocks: const [
            QuarkDocumentParagraph(
              note: 'fn1',
              anchors: ['fn1'],
              characters: 86,
              runs: [
                QuarkDocumentRun(text: 'By the old '),
                QuarkDocumentRun(text: 'statutory', italic: true),
                QuarkDocumentRun(
                  text:
                      ' law of England, the whale was counted a royal fish, '
                      'the head for the king and the tail for the queen.',
                ),
              ],
            ),
          ],
          onClose: () => log('QuarkBookNoteSheet.onClose'),
          onGoToNote: () => log('QuarkBookNoteSheet.onGoToNote'),
          onLinkTap: (href) => log('QuarkBookNoteSheet.onLinkTap($href)'),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookPictureViewer',
    group: 'Books',
    build: (context, log) => SizedBox(
      height: 440,
      child: QuarkBookPictureViewer(
        caption:
            'Chart of Treasure Island showing Spy-glass Hill and the '
            'three red crosses.',
        onClose: () => log('QuarkBookPictureViewer.onClose'),
        child: const SizedBox(
          width: 240,
          height: 160,
          child: ColoredBox(
            color: Color(0xFF334155),
            child: Center(child: Icon(QuarkIcons.image_outlined, size: 48)),
          ),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookFooter',
    group: 'Books',
    build: (context, log) {
      var display = BookProgressDisplay.page;
      return StatefulBuilder(
        builder: (context, setState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QuarkBookFooter(
              display: display,
              currentPage: 87,
              totalPages: 412,
              progress: 0.21,
              chapterTimeLeft: const Duration(minutes: 6),
              bookTimeLeft: const Duration(hours: 2, minutes: 14),
              now: DateTime(2026, 12, 17, 21, 42),
              onTap: () {
                setState(() => display = display.next);
                log('QuarkBookFooter.onTap -> ${display.name}');
              },
            ),
          ],
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkReaderProgressControl',
    group: 'Books',
    build: (context, log) => QuarkReaderProgressControl(
      selected: BookProgressDisplay.chapterTimeLeft,
      onChanged: (display) =>
          log('QuarkReaderProgressControl.onChanged ${display.name}'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderPageTurningControl',
    group: 'Books',
    // Every row, then the reduced-motion variant where the animation is None
    // and the panel says why.
    build: (context, log) {
      var active = false;
      var stopAtChapterEnd = false;
      var mode = BookReadingMode.paged;
      var animation = BookPageAnimation.slide;
      var tapLayout = ReaderTapLayout.standard;
      var volumeKeys = false;
      var keepScreenOn = true;
      var rotation = ReaderRotationLock.followDevice;
      return StatefulBuilder(
        builder: (context, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 32,
          children: [
            for (final reduced in const [false, true])
              QuarkReaderPageTurningControl(
                active: active,
                stopAtChapterEnd: stopAtChapterEnd,
                wordsPerMinute: 250,
                mode: mode,
                onModeChanged: (value) {
                  setState(() => mode = value);
                  log('QuarkReaderPageTurningControl.onModeChanged $value');
                },
                animation: animation,
                reducedMotion: reduced,
                onAnimationChanged: (value) {
                  setState(() => animation = value);
                  log(
                    'QuarkReaderPageTurningControl.onAnimationChanged $value',
                  );
                },
                tapLayout: tapLayout,
                onTapLayoutChanged: (value) {
                  setState(() => tapLayout = value);
                  log(
                    'QuarkReaderPageTurningControl.onTapLayoutChanged $value',
                  );
                },
                volumeKeysTurnPages: volumeKeys,
                onVolumeKeysChanged: (value) {
                  setState(() => volumeKeys = value);
                  log(
                    'QuarkReaderPageTurningControl.onVolumeKeysChanged $value',
                  );
                },
                keepScreenOn: keepScreenOn,
                onKeepScreenOnChanged: (value) {
                  setState(() => keepScreenOn = value);
                  log(
                    'QuarkReaderPageTurningControl.onKeepScreenOnChanged '
                    '$value',
                  );
                },
                rotationLock: rotation,
                onRotationLockChanged: (value) {
                  setState(() => rotation = value);
                  log(
                    'QuarkReaderPageTurningControl.onRotationLockChanged '
                    '$value',
                  );
                },
                onToggleAutoAdvance: () {
                  setState(() => active = !active);
                  log(
                    'QuarkReaderPageTurningControl.onToggleAutoAdvance -> '
                    '$active',
                  );
                },
                onStopAtChapterEndChanged: (value) {
                  setState(() => stopAtChapterEnd = value);
                  log(
                    'QuarkReaderPageTurningControl.onStopAtChapterEndChanged '
                    '$value',
                  );
                },
              ),
          ],
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookAutoAdvanceBar',
    group: 'Books',
    build: (context, log) {
      var wpm = 250;
      var paused = false;
      return StatefulBuilder(
        builder: (context, setState) => Center(
          child: QuarkBookAutoAdvanceBar(
            wordsPerMinute: wpm,
            isPaused: paused,
            onSlower: wpm > 50
                ? () {
                    setState(() => wpm -= 25);
                    log('QuarkBookAutoAdvanceBar.onSlower -> $wpm');
                  }
                : null,
            onFaster: wpm < 800
                ? () {
                    setState(() => wpm += 25);
                    log('QuarkBookAutoAdvanceBar.onFaster -> $wpm');
                  }
                : null,
            onTogglePause: () {
              setState(() => paused = !paused);
              log('QuarkBookAutoAdvanceBar.onTogglePause -> paused=$paused');
            },
            onStop: () => log('QuarkBookAutoAdvanceBar.onStop'),
          ),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookReadAloudBar',
    group: 'Books',
    build: (context, log) {
      var playing = true;
      var speed = 1.0;
      Duration? sleepRemaining;
      var sleepAtChapterEnd = false;
      return StatefulBuilder(
        builder: (context, setState) => Center(
          child: QuarkBookReadAloudBar(
            isPlaying: playing,
            speed: speed,
            sleepRemaining: sleepRemaining,
            sleepAtChapterEnd: sleepAtChapterEnd,
            onPreviousSentence: () =>
                log('QuarkBookReadAloudBar.onPreviousSentence'),
            onTogglePlayPause: () {
              setState(() => playing = !playing);
              log('QuarkBookReadAloudBar.onTogglePlayPause -> $playing');
            },
            onNextSentence: () => log('QuarkBookReadAloudBar.onNextSentence'),
            onSpeedSelected: (value) {
              setState(() => speed = value);
              log('QuarkBookReadAloudBar.onSpeedSelected -> ${value}x');
            },
            onSleepAfter: (duration) {
              setState(() {
                sleepRemaining = duration;
                sleepAtChapterEnd = false;
              });
              log(
                'QuarkBookReadAloudBar.onSleepAfter -> '
                '${duration.inMinutes}m',
              );
            },
            onSleepAtChapterEnd: () {
              setState(() {
                sleepRemaining = null;
                sleepAtChapterEnd = true;
              });
              log('QuarkBookReadAloudBar.onSleepAtChapterEnd');
            },
            onSleepOff: () {
              setState(() {
                sleepRemaining = null;
                sleepAtChapterEnd = false;
              });
              log('QuarkBookReadAloudBar.onSleepOff');
            },
            onOpenVoices: () => log('QuarkBookReadAloudBar.onOpenVoices'),
            onStop: () => log('QuarkBookReadAloudBar.onStop'),
          ),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookReadAloudVoiceSheet',
    group: 'Books',
    build: (context, log) {
      var selected = 'samantha';
      String? sampling;
      var showAll = false;
      const voices = [
        ReadAloudVoiceItem(
          id: 'samantha',
          name: 'Samantha (Enhanced)',
          locale: 'en-US',
          detail: 'Enhanced',
        ),
        ReadAloudVoiceItem(id: 'daniel', name: 'Daniel', locale: 'en-GB'),
        ReadAloudVoiceItem(id: 'thomas', name: 'Thomas', locale: 'fr-FR'),
      ];
      return StatefulBuilder(
        builder: (context, setState) {
          final visible = showAll
              ? voices
              : voices.where((v) => v.locale.startsWith('en')).toList();
          return QuarkBookReadAloudVoiceSheet(
            voices: visible,
            selectedVoiceId: selected,
            samplingVoiceId: sampling,
            showAllLanguages: showAll,
            onSelectVoice: (id) {
              setState(() => selected = id);
              log('QuarkBookReadAloudVoiceSheet.onSelectVoice -> $id');
            },
            onPlaySample: (id) {
              setState(() => sampling = sampling == id ? null : id);
              log('QuarkBookReadAloudVoiceSheet.onPlaySample -> $id');
            },
            onShowAllLanguagesChanged: (value) {
              setState(() => showAll = value);
              log(
                'QuarkBookReadAloudVoiceSheet.onShowAllLanguagesChanged -> '
                '$value',
              );
            },
            onClose: () => log('QuarkBookReadAloudVoiceSheet.onClose'),
            systemVoiceTip:
                'More voices are available free in your device settings.',
          );
        },
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookCountdownLine',
    group: 'Books',
    build: (context, log) => const Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Text('Running (65%)'),
        QuarkBookCountdownLine(progress: 0.65),
        Text('Paused (65%)'),
        QuarkBookCountdownLine(progress: 0.65, isPaused: true),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderWarmthFilter',
    group: 'Books',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        for (final (label, warmth) in const [
          ('Off (0.0)', 0.0),
          ('Gentle (0.4)', 0.4),
          ('Warmest (1.0)', 1.0),
        ])
          QuarkReaderWarmthFilter(
            warmth: warmth,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '$label — Call me Ishmael. Some years ago—never mind how '
                  'long precisely.',
                ),
              ),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderLightControl',
    group: 'Books',
    build: (context, log) => QuarkReaderLightControl(
      warmthStep: 4,
      warmthStepCount: 11,
      onWarmthChanged: (step) =>
          log('QuarkReaderLightControl.onWarmthChanged $step'),
      brightnessStep: 4,
      isMatchingDevice: false,
      onBrightnessChanged: (step) =>
          log('QuarkReaderLightControl.onBrightnessChanged $step'),
      onMatchDevice: () => log('QuarkReaderLightControl.onMatchDevice'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderTextSizeControl',
    group: 'Books',
    build: (context, log) => QuarkReaderTextSizeControl(
      step: 5,
      stepCount: 13,
      onChanged: (step) => log('QuarkReaderTextSizeControl.onChanged $step'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderBoldnessControl',
    group: 'Books',
    build: (context, log) => QuarkReaderBoldnessControl(
      weights: const [
        FontWeight.w400,
        FontWeight.w500,
        FontWeight.w600,
        FontWeight.w700,
      ],
      selected: 1,
      onChanged: (step) => log('QuarkReaderBoldnessControl.onChanged $step'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderPdfViewControl',
    group: 'Books',
    build: (context, log) => QuarkReaderPdfViewControl(
      mode: PdfViewMode.twoPages,
      fit: PdfPageFit.wholePage,
      coverAlone: true,
      trimMargins: true,
      onModeChanged: (mode) =>
          log('QuarkReaderPdfViewControl.onModeChanged ${mode.name}'),
      onFitChanged: (fit) =>
          log('QuarkReaderPdfViewControl.onFitChanged ${fit.name}'),
      onCoverAloneChanged: (value) =>
          log('QuarkReaderPdfViewControl.onCoverAloneChanged $value'),
      onTrimMarginsChanged: (value) =>
          log('QuarkReaderPdfViewControl.onTrimMarginsChanged $value'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderPdfPageColorControl',
    group: 'Books',
    build: (context, log) => QuarkReaderPdfPageColorControl(
      selected: PdfPageColor.sepia,
      onChanged: (color) =>
          log('QuarkReaderPdfPageColorControl.onChanged ${color.name}'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderHyphenationControl',
    group: 'Books',
    build: (context, log) => QuarkReaderHyphenationControl(
      enabled: true,
      textAlign: BookTextAlign.justify,
      onChanged: (value) =>
          log('QuarkReaderHyphenationControl.onChanged $value'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderLayoutSection',
    group: 'Books',
    build: (context, log) => QuarkReaderLayoutSection(
      lineSpacingStep: 2,
      lineSpacingCount: 5,
      onLineSpacingChanged: (step) =>
          log('QuarkReaderLayoutSection.onLineSpacingChanged $step'),
      marginStep: 2,
      marginCount: 5,
      onMarginChanged: (step) =>
          log('QuarkReaderLayoutSection.onMarginChanged $step'),
      paragraphStyle: BookParagraphStyle.gap,
      onParagraphStyleChanged: (style) =>
          log('QuarkReaderLayoutSection.onParagraphStyleChanged ${style.name}'),
      textAlign: BookTextAlign.justify,
      onTextAlignChanged: (align) =>
          log('QuarkReaderLayoutSection.onTextAlignChanged ${align.name}'),
      hyphenate: true,
      onHyphenateChanged: (value) =>
          log('QuarkReaderLayoutSection.onHyphenateChanged $value'),
      letterSpacings: const [0, 0.5, 1.2, 2.4],
      letterSpacingStep: 1,
      onLetterSpacingChanged: (step) =>
          log('QuarkReaderLayoutSection.onLetterSpacingChanged $step'),
      wordSpacings: const [0, 1.5, 3.5, 6.0],
      wordSpacingStep: 1,
      onWordSpacingChanged: (step) =>
          log('QuarkReaderLayoutSection.onWordSpacingChanged $step'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderPageColorControl',
    group: 'Books',
    // Your own is chosen so its colors show; this pair is too close, so the
    // note under them shows too. Edit the palettes in the theme panel.
    build: (context, log) => QuarkReaderPageColorControl(
      palettes: QuarkReaderPalettes.of(context).all,
      selected: QuarkReaderPalette.customId,
      onChanged: (id) => log('QuarkReaderPageColorControl.onChanged $id'),
      customPage: const Color(0xFFFFF9C4),
      customText: const Color(0xFFFFE082),
      onCustomPageChanged: (color) =>
          log('QuarkReaderPageColorControl.onCustomPageChanged $color'),
      onCustomTextChanged: (color) =>
          log('QuarkReaderPageColorControl.onCustomTextChanged $color'),
      dimPictures: true,
      onDimPicturesChanged: (value) =>
          log('QuarkReaderPageColorControl.onDimPicturesChanged $value'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderNightControl',
    group: 'Books',
    build: (context, log) => QuarkReaderNightControl(
      enabled: true,
      start: const TimeOfDay(hour: 21, minute: 0),
      end: const TimeOfDay(hour: 7, minute: 0),
      onEnabledChanged: (value) =>
          log('QuarkReaderNightControl.onEnabledChanged $value'),
      onStartChanged: (time) =>
          log('QuarkReaderNightControl.onStartChanged $time'),
      onEndChanged: (time) => log('QuarkReaderNightControl.onEndChanged $time'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderFontControl',
    group: 'Books',
    // The gallery's main loads each font's regular face, so every name is
    // drawn in its own face here.
    build: (context, log) => SingleChildScrollView(
      child: QuarkReaderFontControl(
        fonts: BookFont.values,
        selected: BookFont.newsreader,
        onChanged: (font) =>
            log('QuarkReaderFontControl.onChanged ${font.name}'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderStylesSection',
    group: 'Books',
    build: (context, log) => SingleChildScrollView(
      child: QuarkReaderStylesSection(
        styles: [
          BookReaderStyleItem(
            id: 'standard',
            name: 'Standard',
            previewFaces: [
              (QuarkTokens.light.background, QuarkTokens.light.foreground),
              (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
            ],
            isBuiltIn: true,
          ),
          BookReaderStyleItem(
            id: 'largePrint',
            name: 'Large print',
            previewFaces: [
              (QuarkTokens.light.background, QuarkTokens.light.foreground),
              (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
            ],
            fontFamily: BookFont.atkinsonHyperlegible.fontFamily,
            fontWeight: FontWeight.w500,
            isBuiltIn: true,
          ),
          const BookReaderStyleItem(
            id: 'highContrast',
            name: 'High contrast',
            previewFaces: [(Color(0xFF000000), Color(0xFFFFFFFF))],
            fontWeight: FontWeight.w700,
            isBuiltIn: true,
          ),
          BookReaderStyleItem(
            id: 'compact',
            name: 'Compact',
            previewFaces: [
              (QuarkTokens.light.background, QuarkTokens.light.foreground),
              (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
            ],
            isBuiltIn: true,
          ),
          const BookReaderStyleItem(
            id: 'night',
            name: 'Night',
            previewFaces: [(Color(0xFF000000), Color(0xFFC8A97E))],
            isBuiltIn: true,
          ),
          BookReaderStyleItem(
            id: 'evening',
            name: 'Evening',
            previewFaces: [
              (
                QuarkReaderPalettes.standard.sepia.page,
                QuarkReaderPalettes.standard.sepia.text,
              ),
            ],
          ),
        ],
        selectedId: 'evening',
        isEdited: true,
        onSelect: (id) => log('QuarkReaderStylesSection.onSelect $id'),
        onSaveAsStyle: () => log('QuarkReaderStylesSection.onSaveAsStyle'),
        onUpdateSelected: () =>
            log('QuarkReaderStylesSection.onUpdateSelected'),
        onRename: (id) => log('QuarkReaderStylesSection.onRename $id'),
        onDelete: (id) => log('QuarkReaderStylesSection.onDelete $id'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReaderComfortControl',
    group: 'Books',
    build: (context, log) => SingleChildScrollView(
      child: QuarkReaderComfortControl(
        settings: const ReadingRulerSettings(
          enabled: true,
          style: ReadingRulerStyle.dimmed,
          lines: 2,
          color: ReadingRulerColor.blue,
          strength: ReadingRulerStrength.medium,
        ),
        palette: QuarkReaderPalettes.of(context).paper,
        onChanged: (ruler) => log(
          'QuarkReaderComfortControl.onChanged '
          'enabled=${ruler.enabled} style=${ruler.style.name} '
          'lines=${ruler.lines} color=${ruler.color.name} '
          'strength=${ruler.strength.name}',
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReadingRuler',
    group: 'Books',
    // Tinted band, dimmed outside style, and reduced-motion instant movement
    // over sample book lines. Drag the band or tap the edge arrows to log.
    build: (context, log) {
      const sampleLines = [
        ReadingRulerLine(top: 16, bottom: 48),
        ReadingRulerLine(top: 48, bottom: 80),
        ReadingRulerLine(top: 80, bottom: 112),
        ReadingRulerLine(top: 112, bottom: 144),
        ReadingRulerLine(top: 144, bottom: 176),
        ReadingRulerLine(top: 176, bottom: 208),
      ];
      final sampleText = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < sampleLines.length; i++)
              SizedBox(
                height: 32,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Line ${i + 1}: Call me Ishmael, some years ago on the sea.',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
          ],
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          const Text('Tinted band (1 line)'),
          SizedBox(
            height: 224,
            child: Stack(
              fit: StackFit.expand,
              children: [
                sampleText,
                QuarkReadingRuler(
                  lines: sampleLines,
                  activeLine: 1,
                  settings: const ReadingRulerSettings(
                    enabled: true,
                    style: ReadingRulerStyle.tinted,
                    lines: 1,
                    color: ReadingRulerColor.yellow,
                    strength: ReadingRulerStrength.medium,
                  ),
                  onLineChanged: (line) =>
                      log('QuarkReadingRuler.tinted.onLineChanged $line'),
                ),
              ],
            ),
          ),
          const Text('Dimmed outside (2 lines)'),
          SizedBox(
            height: 224,
            child: Stack(
              fit: StackFit.expand,
              children: [
                sampleText,
                QuarkReadingRuler(
                  lines: sampleLines,
                  activeLine: 2,
                  settings: const ReadingRulerSettings(
                    enabled: true,
                    style: ReadingRulerStyle.dimmed,
                    lines: 2,
                    color: ReadingRulerColor.blue,
                    strength: ReadingRulerStrength.medium,
                  ),
                  onLineChanged: (line) =>
                      log('QuarkReadingRuler.dimmed.onLineChanged $line'),
                ),
              ],
            ),
          ),
          const Text('Reduced motion (instant move)'),
          SizedBox(
            height: 224,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  sampleText,
                  QuarkReadingRuler(
                    lines: sampleLines,
                    activeLine: 1,
                    settings: const ReadingRulerSettings(
                      enabled: true,
                      style: ReadingRulerStyle.tinted,
                      lines: 3,
                      color: ReadingRulerColor.green,
                      strength: ReadingRulerStrength.strong,
                    ),
                    onLineChanged: (line) => log(
                      'QuarkReadingRuler.reducedMotion.onLineChanged $line',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkDocumentLayout',
    group: 'Documents',
    build: (context, log) {
      final tokens = QuarkTokens.of(context);
      // The gallery is wide, so this shows the page card. Narrow the window
      // below 600dp to see the phone layout, with the format bar at the foot.
      return SizedBox(
        height: 360,
        child: QuarkDocumentLayout(
          pageColor: tokens.card,
          pageBorderColor: tokens.border,
          statusBar: const Padding(
            padding: EdgeInsets.all(8),
            child: Text('120 words'),
          ),
          formatBar: QuarkFormatBar(
            onUndo: () => log('QuarkFormatBar.onUndo'),
            onRedo: null,
            onBold: () => log('QuarkFormatBar.onBold'),
            onItalic: () => log('QuarkFormatBar.onItalic'),
            onHeading: () => log('QuarkFormatBar.onHeading'),
            onList: () => log('QuarkFormatBar.onList'),
            onDone: () => log('QuarkFormatBar.onDone'),
          ),
          page: const Text(
            'Dear neighbors,\n\nThe garden club meets on Saturday at ten.',
            style: TextStyle(fontSize: 14, height: 1.7),
          ),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkFormatBar',
    group: 'Documents',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        QuarkFormatBar(
          onUndo: () => log('QuarkFormatBar.onUndo'),
          onRedo: () => log('QuarkFormatBar.onRedo'),
          bold: true,
          onBold: () => log('QuarkFormatBar.onBold'),
          onItalic: () => log('QuarkFormatBar.onItalic'),
          heading: true,
          onHeading: () => log('QuarkFormatBar.onHeading'),
          onList: () => log('QuarkFormatBar.onList'),
          onDone: () => log('QuarkFormatBar.onDone'),
        ),
        const Text('Nothing to undo or redo, no Done'),
        QuarkFormatBar(
          onUndo: null,
          onRedo: null,
          onBold: () => log('QuarkFormatBar.onBold'),
          onItalic: () => log('QuarkFormatBar.onItalic'),
          onHeading: () => log('QuarkFormatBar.onHeading'),
          onList: () => log('QuarkFormatBar.onList'),
          list: true,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkDocumentProperties',
    group: 'Documents',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        QuarkDocumentProperties(properties: _galleryDocumentProperties),
        const Text('Loading'),
        const SizedBox(
          height: 160,
          child: QuarkDocumentProperties(isLoading: true),
        ),
        const Text('Failed to load'),
        SizedBox(
          height: 260,
          child: QuarkDocumentProperties(
            error: "Couldn't load properties.",
            onRetry: () => log('QuarkDocumentProperties.onRetry'),
          ),
        ),
        const Text('No saved properties'),
        const SizedBox(
          height: 220,
          child: QuarkDocumentProperties(properties: DocumentProperties()),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkModelViewer',
    group: '3D models',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        SizedBox(height: 480, child: ModelViewerDemo(log: log)),
        const Text('Loading'),
        const SizedBox(
          height: 160,
          child: QuarkModelViewer(mesh: null, isLoading: true),
        ),
        const Text('Failed to load'),
        SizedBox(
          height: 260,
          child: QuarkModelViewer(
            mesh: null,
            error: "Couldn't load the model.",
            onRetry: () => log('QuarkModelViewer.onRetry'),
          ),
        ),
        const Text('Nothing to draw'),
        const SizedBox(height: 220, child: QuarkModelViewer(mesh: null)),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkGcodeViewer',
    group: '3D models',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        SizedBox(height: 480, child: GcodeViewerDemo(log: log)),
        const Text('Reading a large file'),
        const SizedBox(
          height: 160,
          child: QuarkGcodeViewer(
            toolpath: null,
            isLoading: true,
            loadProgress: 0.4,
          ),
        ),
        const Text('Failed to load'),
        SizedBox(
          height: 260,
          child: QuarkGcodeViewer(
            toolpath: null,
            error: "Couldn't load the toolpath.",
            onRetry: () => log('QuarkGcodeViewer.onRetry'),
          ),
        ),
        const Text('Nothing to draw'),
        const SizedBox(
          height: 220,
          child: QuarkGcodeViewer(toolpath: QuarkGcodeToolpath.empty),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'FileBreadcrumbBar',
    group: 'File browser',
    build: (context, log) => FileBreadcrumbBar(
      currentPath: '/photos/2024/june',
      isSearchMode: false,
      onGoHome: () => log('FileBreadcrumbBar.onGoHome'),
      onGoUp: () => log('FileBreadcrumbBar.onGoUp'),
      onPathSelected: (path) => log('FileBreadcrumbBar.onPathSelected($path)'),
    ),
  ),
  GalleryEntry(
    name: 'FileBrowserHeader',
    group: 'File browser',
    build: (context, log) => FileBrowserHeader(
      isSearchMode: true,
      searchQuery: 'invoice',
      resultCount: 4,
      onClose: () => log('FileBrowserHeader.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'FileSelectionBar',
    group: 'File browser',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FileSelectionBar(
          selectedCount: 2,
          totalCount: 7,
          onSelectAll: () => log('FileSelectionBar.onSelectAll'),
          onDeselectAll: () => log('FileSelectionBar.onDeselectAll'),
          onCancel: () => log('FileSelectionBar.onCancel'),
          onDelete: () => log('FileSelectionBar.onDelete'),
        ),
        const SizedBox(height: 16),
        // The trash's variant: restore, and a delete that is permanent.
        FileSelectionBar(
          selectedCount: 2,
          totalCount: 7,
          onSelectAll: () => log('FileSelectionBar.onSelectAll'),
          onDeselectAll: () => log('FileSelectionBar.onDeselectAll'),
          onCancel: () => log('FileSelectionBar.onCancel'),
          onRestore: () => log('FileSelectionBar.onRestore'),
          onDelete: () => log('FileSelectionBar.onDelete'),
          deleteTooltip: 'Delete permanently',
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'FileShortcutBar',
    group: 'File browser',
    build: (context, log) => FileShortcutBar(
      shortcuts: const [
        FileShortcut(id: 'my_files', label: 'My files', icon: QuarkIcons.home),
        FileShortcut(
          id: 'groups',
          label: 'Groups',
          icon: QuarkIcons.group_outlined,
        ),
        FileShortcut(
          id: 'all_files',
          label: 'All files',
          icon: QuarkIcons.folder,
        ),
      ],
      onSelected: (id) => log('FileShortcutBar.onSelected($id)'),
    ),
  ),
  GalleryEntry(
    name: 'FileNameText',
    group: 'File browser',
    build: (context, log) => const SizedBox(
      width: 180,
      child: FileNameText('Budget 2026 quarterly projections.qsheet'),
    ),
  ),
  GalleryEntry(
    name: 'FileSortViewBar',
    group: 'File browser',
    build: (context, log) => FileSortViewBar(
      lead: const Text('My files'),
      sortLabel: 'Name',
      ascending: true,
      onPressed: () => log('FileSortViewBar.onPressed'),
    ),
  ),
  GalleryEntry(
    name: 'FileSortViewSheet',
    group: 'File browser',
    build: (context, log) => QuarkSheet(
      title: 'Sort and view',
      onClose: () => log('QuarkSheet.onClose'),
      child: FileSortViewSheet(
        sortOptions: const ['Name', 'Modified', 'Size'],
        selectedSort: 'Name',
        ascending: true,
        isGridView: false,
        isGroupedByDevice: false,
        devices: const [
          FileDeviceChoice(id: 'internal', label: 'Internal', selected: true),
          FileDeviceChoice(id: 'usb', label: 'USB drive', selected: false),
        ],
        onSortSelected: (s) => log('FileSortViewSheet.onSortSelected($s)'),
        onAscendingChanged: (a) =>
            log('FileSortViewSheet.onAscendingChanged($a)'),
        onGridViewChanged: (g) =>
            log('FileSortViewSheet.onGridViewChanged($g)'),
        onGroupedByDeviceChanged: (g) =>
            log('FileSortViewSheet.onGroupedByDeviceChanged($g)'),
        onDeviceToggled: (id) => log('FileSortViewSheet.onDeviceToggled($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'SharedRootsSheet',
    group: 'File browser',
    build: (context, log) => QuarkSheet(
      title: 'Shared with me',
      onClose: () => log('QuarkSheet.onClose'),
      child: SharedRootsSheet(
        items: const [
          SharedRootItem(
            path: 'users/alice/Trip',
            name: 'Trip',
            owner: 'alice',
          ),
          SharedRootItem(path: 'Family', name: 'Family', owner: 'carol'),
          SharedRootItem(path: 'Loose', name: 'Loose'),
        ],
        onPicked: (path) => log('SharedRootsSheet.onPicked($path)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'NewFileDialog',
    group: 'File browser',
    build: (context, log) => NewFileDialog(
      onCreate: (name) => log('NewFileDialog.onCreate($name)'),
      onCancel: () => log('NewFileDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'UploadConflictDialog',
    group: 'File browser',
    build: (context, log) => UploadConflictDialog(
      fileName: 'holiday.jpg',
      showApplyToAll: true,
      applyToAll: false,
      onApplyToAllChanged: (value) =>
          log('UploadConflictDialog.onApplyToAllChanged($value)'),
      onKeepBoth: () => log('UploadConflictDialog.onKeepBoth'),
      onReplace: () => log('UploadConflictDialog.onReplace'),
      onCancel: () => log('UploadConflictDialog.onCancel'),
    ),
  ),

  GalleryEntry(
    name: 'QuarkFolderPicker',
    group: 'Files',
    build: (context, log) => QuarkFolderPicker(
      folders: const [
        QuarkFolderEntry(path: '/Documents/Taxes', name: 'Taxes'),
        QuarkFolderEntry(path: '/Documents/Travel', name: 'Travel'),
      ],
      currentPath: '/Documents',
      currentName: 'Documents',
      canGoUp: true,
      onOpen: (folder) => log('QuarkFolderPicker.onOpen(${folder.path})'),
      onUp: () => log('QuarkFolderPicker.onUp'),
      onSelect: () => log('QuarkFolderPicker.onSelect'),
    ),
  ),

  GalleryEntry(
    name: 'VoiceMemoRecorderPanel',
    group: 'Files',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final status in VoiceMemoRecorderStatus.values)
          VoiceMemoRecorderPanel(
            status: status,
            elapsed: const Duration(minutes: 1, seconds: 5),
            message: status == VoiceMemoRecorderStatus.blocked
                ? "Quark can't hear you yet. To record, open your phone's "
                      'Settings, find Quark, turn on Microphone, then come '
                      'back and try again.'
                : null,
            onStop: () => log('VoiceMemoRecorderPanel.onStop'),
            onCancel: () => log('VoiceMemoRecorderPanel.onCancel'),
            onRetry: () => log('VoiceMemoRecorderPanel.onRetry'),
          ),
        // Reduced motion: the loader pulses instead of spinning.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: VoiceMemoRecorderPanel(
            status: VoiceMemoRecorderStatus.starting,
            elapsed: Duration.zero,
            onStop: () => log('VoiceMemoRecorderPanel.onStop'),
            onCancel: () => log('VoiceMemoRecorderPanel.onCancel'),
            onRetry: () => log('VoiceMemoRecorderPanel.onRetry'),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkFileTree',
    group: 'Files',
    build: (context, log) {
      final colors = DeviceTag.colorsFor(context, ['', 'usb1']);
      final internal = QuarkFileTreeDevice(
        name: 'Internal',
        color: colors['']!,
      );
      final usb = QuarkFileTreeDevice(
        name: 'USB stick',
        color: colors['usb1']!,
      );
      final expanded = <String>{'Photos'};
      String? selected = 'Photos/beach.jpg';
      return StatefulBuilder(
        builder: (context, setState) => SizedBox(
          height: 420,
          width: 320,
          child: QuarkFileTree(
            items: [
              QuarkFileTreeNode(
                id: 'Documents',
                depth: 0,
                name: 'Documents',
                kind: QuarkFileKind.folder,
                isExpanded: expanded.contains('Documents'),
                devices: [internal],
              ),
              if (expanded.contains('Documents'))
                const QuarkFileTreeMessage(
                  id: 'Documents/#empty',
                  depth: 1,
                  parentId: 'Documents',
                  message: 'Empty folder',
                ),
              QuarkFileTreeNode(
                id: 'Photos',
                depth: 0,
                name: 'Photos',
                kind: QuarkFileKind.folder,
                isExpanded: expanded.contains('Photos'),
                devices: [internal, usb],
              ),
              if (expanded.contains('Photos')) ...[
                QuarkFileTreeNode(
                  id: 'Photos/beach.jpg',
                  depth: 1,
                  name: 'beach.jpg',
                  kind: QuarkFileKind.image,
                  devices: [internal],
                ),
                QuarkFileTreeNode(
                  id: 'Photos/trip.mp4',
                  depth: 1,
                  name: 'trip.mp4',
                  kind: QuarkFileKind.video,
                  devices: [usb],
                ),
              ],
              QuarkFileTreeNode(
                id: 'Backups',
                depth: 0,
                name: 'Backups',
                kind: QuarkFileKind.folder,
                isExpanded: expanded.contains('Backups'),
                devices: [usb],
              ),
              if (expanded.contains('Backups'))
                const QuarkFileTreeMessage(
                  id: 'Backups/#error',
                  depth: 1,
                  parentId: 'Backups',
                  message: "Couldn't load this folder.",
                  isError: true,
                ),
              QuarkFileTreeNode(
                id: 'notes.md',
                depth: 0,
                name: 'notes.md',
                kind: QuarkFileKind.document,
                devices: [internal],
              ),
            ],
            selectedId: selected,
            onToggle: (id) {
              log('QuarkFileTree.onToggle($id)');
              setState(() {
                if (!expanded.remove(id)) expanded.add(id);
              });
            },
            onOpen: (id) {
              log('QuarkFileTree.onOpen($id)');
              setState(() => selected = id);
            },
            onRetryFolder: (id) => log('QuarkFileTree.onRetryFolder($id)'),
            onContextMenu: (id, _) => log('QuarkFileTree.onContextMenu($id)'),
          ),
        ),
      );
    },
  ),

  GalleryEntry(
    name: 'FileVersionsPanel',
    group: 'File versions',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 420,
          child: QuarkSheet(
            title: 'Version history · notes.md',
            onClose: () => log('QuarkSheet.onClose'),
            child: FileVersionsPanel(
              usageLabel: '4.4 KB',
              versions: [
                FileVersionItem(
                  id: 'v3',
                  createdAt: DateTime(2026, 10, 11, 15, 4),
                  sizeLabel: '2.0 KB',
                  author: 'You',
                  label: 'Before restore',
                ),
                FileVersionItem(
                  id: 'v2',
                  createdAt: DateTime(2026, 10, 10, 9, 30),
                  sizeLabel: '1.5 KB',
                  author: 'alice',
                  label: 'Final draft',
                  isNamed: true,
                ),
                FileVersionItem(
                  id: 'v1',
                  createdAt: DateTime(2026, 10, 9, 8),
                  sizeLabel: '900 B',
                  author: 'System',
                ),
              ],
              busyId: 'v2',
              notice: 'Restored the version from Oct 9, 2026, 8:00 AM.',
              onPreview: (id) => log('FileVersionsPanel.onPreview($id)'),
              onCompare: (id) => log('FileVersionsPanel.onCompare($id)'),
              onToggleCompareMode: () =>
                  log('FileVersionsPanel.onToggleCompareMode'),
              onRestore: (id) => log('FileVersionsPanel.onRestore($id)'),
              onDelete: (id) => log('FileVersionsPanel.onDelete($id)'),
              onSaveNamed: () => log('FileVersionsPanel.onSaveNamed'),
              onRefresh: () => log('FileVersionsPanel.onRefresh'),
            ),
          ),
        ),
        SizedBox(
          width: 420,
          child: QuarkSheet(
            title: 'Version history · compare two',
            onClose: () => log('QuarkSheet.onClose'),
            child: FileVersionsPanel(
              usageLabel: '4.4 KB',
              compareSelectedIds: const {'v1', 'v2'},
              versions: [
                FileVersionItem(
                  id: 'v3',
                  createdAt: DateTime(2026, 10, 11, 15, 4),
                  sizeLabel: '2.0 KB',
                  author: 'You',
                  label: 'Before restore',
                ),
                FileVersionItem(
                  id: 'v2',
                  createdAt: DateTime(2026, 10, 10, 9, 30),
                  sizeLabel: '1.5 KB',
                  author: 'alice',
                  label: 'Final draft',
                  isNamed: true,
                ),
                FileVersionItem(
                  id: 'v1',
                  createdAt: DateTime(2026, 10, 9, 8),
                  sizeLabel: '900 B',
                  author: 'System',
                ),
              ],
              onToggleCompareMode: () =>
                  log('FileVersionsPanel.onToggleCompareMode'),
              onToggleCompareVersion: (id) =>
                  log('FileVersionsPanel.onToggleCompareVersion($id)'),
              onCompareSelected: () =>
                  log('FileVersionsPanel.onCompareSelected'),
              onRefresh: () => log('FileVersionsPanel.onRefresh'),
            ),
          ),
        ),
        SizedBox(
          width: 420,
          child: QuarkSheet(
            title: 'Version history · empty.txt',
            onClose: () => log('QuarkSheet.onClose'),
            child: FileVersionsPanel(
              versions: const [],
              error: "Couldn't load the versions.",
              onRefresh: () => log('FileVersionsPanel.onRefresh'),
            ),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'VersionHistoryButton',
    group: 'File versions',
    build: (context, log) => Wrap(
      spacing: 16,
      children: [
        VersionHistoryButton(
          onPressed: () => log('VersionHistoryButton.onPressed'),
        ),
        const VersionHistoryButton(
          key: ValueKey('version_history_button_disabled'),
          onPressed: null,
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'VersionRetentionPanel',
    group: 'File versions',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 420,
          child: QuarkSheet(
            title: 'Version history · Documents',
            onClose: () => log('QuarkSheet.onClose'),
            child: VersionRetentionPanel(
              maxVersions: 5,
              maxAgeDays: 30,
              defaultMaxVersions: 50,
              defaultMaxAgeDays: 90,
              usage: const VersionRetentionUsage(
                files: 6,
                versions: 48,
                sizeLabel: '12 MB',
              ),
              removes: const VersionRetentionUsage(
                files: 3,
                versions: 34,
                sizeLabel: '9.1 MB',
                deletedFiles: 1,
              ),
              canSave: true,
              onMaxVersionsChanged: (n) =>
                  log('VersionRetentionPanel.onMaxVersionsChanged($n)'),
              onMaxAgeDaysChanged: (d) =>
                  log('VersionRetentionPanel.onMaxAgeDaysChanged($d)'),
              onSave: () => log('VersionRetentionPanel.onSave'),
            ),
          ),
        ),
        SizedBox(
          width: 420,
          child: QuarkSheet(
            title: 'Version history · Notes',
            onClose: () => log('QuarkSheet.onClose'),
            child: VersionRetentionPanel(
              maxVersions: 50,
              maxAgeDays: 90,
              defaultMaxVersions: 50,
              defaultMaxAgeDays: 90,
              usage: const VersionRetentionUsage(
                files: 0,
                versions: 0,
                sizeLabel: '0 B',
              ),
              notice: 'Saved. Older versions are being removed.',
              onMaxVersionsChanged: (n) =>
                  log('VersionRetentionPanel.onMaxVersionsChanged($n)'),
              onMaxAgeDaysChanged: (d) =>
                  log('VersionRetentionPanel.onMaxAgeDaysChanged($d)'),
              onSave: () => log('VersionRetentionPanel.onSave'),
            ),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'TextDiffView',
    group: 'File versions',
    build: (context, log) => const SizedBox(
      height: 360,
      child: TextDiffView(
        beforeLabel: 'Oct 9, 2026, 8:00 AM',
        afterLabel: 'Now',
        lines: [
          TextDiffLine(
            kind: TextDiffKind.unchanged,
            text: '# Trip notes',
            oldNumber: 1,
            newNumber: 1,
          ),
          TextDiffLine(
            kind: TextDiffKind.removed,
            text: 'Leave Friday morning.',
            oldNumber: 2,
          ),
          TextDiffLine(
            kind: TextDiffKind.added,
            text: 'Leave Thursday night.',
            newNumber: 2,
          ),
          TextDiffLine(
            kind: TextDiffKind.unchanged,
            text: 'Pack the tent.',
            oldNumber: 3,
            newNumber: 3,
          ),
          TextDiffLine.gap(24),
          TextDiffLine(
            kind: TextDiffKind.added,
            text: 'Bring the spare charger.',
            newNumber: 28,
          ),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'SideBySideCompare',
    group: 'File versions',
    build: (context, log) => SizedBox(
      height: 360,
      child: SideBySideCompare(
        beforeLabel: 'Oct 9, 2026, 8:00 AM',
        afterLabel: 'Now',
        before: ColoredBox(
          color: QuarkTokens.of(context).border,
          child: const Center(child: Text('The saved version')),
        ),
        after: ColoredBox(
          color: QuarkTokens.of(context).card,
          child: const Center(child: Text('The file now')),
        ),
      ),
    ),
  ),

  GalleryEntry(
    name: 'JobsBadge',
    group: 'Jobs',
    build: (context, log) => Row(
      children: [
        JobsBadge(runningCount: 0, onTap: () => log('JobsBadge(0).onTap')),
        const Text('0 hides the badge; 2 shows it:'),
        JobsBadge(runningCount: 2, onTap: () => log('JobsBadge(2).onTap')),
      ],
    ),
  ),
  GalleryEntry(
    name: 'JobList',
    group: 'Jobs',
    build: (context, log) => SizedBox(
      height: 360,
      child: JobList(
        uploads: _galleryUploads,
        items: _galleryJobs,
        onCancelUpload: (id) => log('JobList.onCancelUpload($id)'),
        onCancel: (id) => log('JobList.onCancel($id)'),
        onRetry: (id) => log('JobList.onRetry($id)'),
      ),
    ),
  ),

  GalleryEntry(
    name: 'QuarkQrCode',
    group: 'Core',
    build: (context, log) => const Center(
      child: QuarkQrCode(
        data: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
        semanticLabel: 'Code to scan with a phone’s camera',
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkProgressRow',
    group: 'Core',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkProgressRow(
          key: const ValueKey('upload_row_gallery'),
          title: 'vacation.mov',
          subtitle: '/Videos/2026',
          status: 'Uploading · 412 MB of 1.2 GB · 8.4 MB/s',
          progress: 0.34,
          actions: [
            TextButton(
              onPressed: () => log('QuarkProgressRow.Cancel'),
              child: const Text('Cancel'),
            ),
          ],
        ),
        QuarkProgressRow(
          title: 'Convert holiday.heic',
          status: 'Failed · 0:42 · Attempt 2',
          statusColor: QuarkTokens.of(context).error,
          actions: [
            TextButton(
              onPressed: () => log('QuarkProgressRow.Retry'),
              child: const Text('Retry'),
            ),
          ],
        ),
        const QuarkProgressRow(title: 'notes.txt', status: 'Uploaded · 4 KB'),
      ],
    ),
  ),

  GalleryEntry(
    name: 'PhotoSelectionBar',
    group: 'Photos',
    build: (context, log) => Column(
      children: [
        PhotoSelectionBar(
          selectedCount: 3,
          onAddToAlbum: () => log('PhotoSelectionBar.onAddToAlbum'),
          onFavorite: () => log('PhotoSelectionBar.onFavorite'),
          onDownload: () => log('PhotoSelectionBar.onDownload'),
          onSaveToPhone: () => log('PhotoSelectionBar.onSaveToPhone'),
          onExport: () => log('PhotoSelectionBar.onExport'),
          onTag: () => log('PhotoSelectionBar.onTag'),
          onLocation: () => log('PhotoSelectionBar.onLocation'),
          onAdjustDate: () => log('PhotoSelectionBar.onAdjustDate'),
          onSlideshow: () => log('PhotoSelectionBar.onSlideshow'),
          onCast: () => log('PhotoSelectionBar.onCast'),
          onCopy: () => log('PhotoSelectionBar.onCopy'),
          onCollage: () => log('PhotoSelectionBar.onCollage'),
          onAnimation: () => log('PhotoSelectionBar.onAnimation'),
          onAddToSharedLibrary: () =>
              log('PhotoSelectionBar.onAddToSharedLibrary'),
          onRemoveFromSharedLibrary: () =>
              log('PhotoSelectionBar.onRemoveFromSharedLibrary'),
          onArchive: () => log('PhotoSelectionBar.onArchive'),
          onPrivate: () => log('PhotoSelectionBar.onPrivate'),
          onApplyPreset: () => log('PhotoSelectionBar.onApplyPreset'),
          onPasteEdits: () => log('PhotoSelectionBar.onPasteEdits'),
          onDelete: () => log('PhotoSelectionBar.onDelete'),
        ),
        const SizedBox(height: 16),
        // The private collection: no albums, and the mark comes off.
        PhotoSelectionBar(
          selectedCount: 2,
          inPrivate: true,
          onPrivate: () => log('PhotoSelectionBar.onPrivate (remove)'),
          onDelete: () => log('PhotoSelectionBar.onDelete'),
        ),
        const SizedBox(height: 16),
        // One photo, all favorites, in an album: Share and Remove show.
        PhotoSelectionBar(
          selectedCount: 1,
          allFavorites: true,
          onAddToAlbum: () => log('PhotoSelectionBar.onAddToAlbum'),
          onFavorite: () => log('PhotoSelectionBar.onFavorite (unfavorite)'),
          onDownload: () => log('PhotoSelectionBar.onDownload'),
          onShare: () => log('PhotoSelectionBar.onShare'),
          onCopy: () => log('PhotoSelectionBar.onCopy'),
          onRemoveFromAlbum: () => log('PhotoSelectionBar.onRemoveFromAlbum'),
          onDelete: () => log('PhotoSelectionBar.onDelete'),
        ),
        const SizedBox(height: 16),
        // A phone photo in the selection turns the Quark actions off.
        PhotoSelectionBar(
          selectedCount: 2,
          onAddToAlbum: () => log('PhotoSelectionBar.onAddToAlbum'),
          onFavorite: () => log('never called'),
          onDownload: () => log('never called'),
          onDelete: () => log('never called'),
          quarkOnlyDisabledReason: 'Only works on photos stored on your Quark.',
        ),
        const SizedBox(height: 16),
        PhotoSelectionBar(
          selectedCount: 0,
          onAddToAlbum: () => log('never called'),
          onDelete: () => log('never called'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoViewerActionBar',
    group: 'Photos',
    build: (context, log) => Column(
      children: [
        PhotoViewerActionBar(
          onShare: () => log('PhotoViewerActionBar.onShare'),
          onFavorite: () => log('PhotoViewerActionBar.onFavorite'),
          onEdit: () => log('PhotoViewerActionBar.onEdit'),
          onInfo: () => log('PhotoViewerActionBar.onInfo'),
          onDelete: () => log('PhotoViewerActionBar.onDelete'),
        ),
        const SizedBox(height: 16),
        // A favorite with its details open.
        PhotoViewerActionBar(
          isFavorite: true,
          infoOpen: true,
          onShare: () => log('PhotoViewerActionBar.onShare'),
          onFavorite: () => log('PhotoViewerActionBar.onFavorite (unfavorite)'),
          onEdit: () => log('PhotoViewerActionBar.onEdit'),
          onInfo: () => log('PhotoViewerActionBar.onInfo (close)'),
          onDelete: () => log('PhotoViewerActionBar.onDelete'),
        ),
        const SizedBox(height: 16),
        // A photo only the phone has: Info alone.
        PhotoViewerActionBar(onInfo: () => log('PhotoViewerActionBar.onInfo')),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoEditFinishBar',
    group: 'Photos',
    build: (context, log) => Column(
      children: [
        PhotoEditFinishBar(
          hasChanges: true,
          onCancel: () => log('PhotoEditFinishBar.onCancel'),
          onSaveCopy: () => log('PhotoEditFinishBar.onSaveCopy'),
          onSave: () => log('PhotoEditFinishBar.onSave'),
        ),
        // Nothing changed yet: only Cancel answers.
        PhotoEditFinishBar(
          hasChanges: false,
          onCancel: () => log('PhotoEditFinishBar.onCancel (no changes)'),
          onSaveCopy: () {},
          onSave: () {},
        ),
        // A save in flight.
        PhotoEditFinishBar(
          hasChanges: true,
          isSaving: true,
          onCancel: () {},
          onSaveCopy: () {},
          onSave: () {},
        ),
        // Every kept mark erased: Save puts the original back, and a copy
        // would hold nothing new.
        PhotoEditFinishBar(
          hasChanges: true,
          onCancel: () => log('PhotoEditFinishBar.onCancel'),
          onSaveCopy: null,
          onSave: () => log('PhotoEditFinishBar.onSave (revert)'),
        ),
        // A photo that cannot be saved over: the copy is the only save.
        PhotoEditFinishBar(
          hasChanges: true,
          onCancel: () => log('PhotoEditFinishBar.onCancel'),
          onSaveCopy: () => log('PhotoEditFinishBar.onSaveCopy (read-only)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'RawDevelopControls',
    group: 'Photos',
    build: (context, log) {
      var recipe = const RawDevelopRecipe(
        exposure: 0.5,
        warmth: 0.25,
        highlights: 0.6,
      );
      var autoOn = false;
      return StatefulBuilder(
        builder: (context, setState) => RawDevelopControls(
          recipe: recipe,
          autoOn: autoOn,
          onAuto: () {
            log('RawDevelopControls.onAuto(autoOn: ${!autoOn})');
            setState(() {
              autoOn = !autoOn;
              if (autoOn) {
                recipe = const RawDevelopRecipe(
                  exposure: 0.35,
                  warmth: 0.15,
                  highlights: 0.45,
                );
              }
            });
          },
          onChanged: (value) {
            log('RawDevelopControls.onChanged(${value.toJson()})');
            setState(() {
              recipe = value;
              autoOn = false;
            });
          },
          onChangeEnd: () => log('RawDevelopControls.onChangeEnd'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoAdjustControls',
    group: 'Photos',
    build: (context, log) {
      // Shadows lifted, a little sharpening, and a soft dark vignette.
      var adjustments = const PhotoAdjustments()
          .withValue(PhotoAdjustment.shadows, 0.3)
          .withValue(PhotoAdjustment.sharpenAmount, 0.4)
          .withValue(PhotoAdjustment.vignetteAmount, -0.3);
      var channels = const <PhotoAdjustmentGroup, PhotoChannel>{};
      var hslBand = PhotoColorBand.red;
      return StatefulBuilder(
        builder: (context, setState) => PhotoAdjustControls(
          adjustments: adjustments,
          onChanged: (value) {
            log('PhotoAdjustControls.onChanged(${value.toJson()})');
            setState(() => adjustments = value);
          },
          onChangeEnd: () => log('PhotoAdjustControls.onChangeEnd'),
          channels: channels,
          onChannelChanged: (group, channel) {
            log('PhotoAdjustControls.onChannelChanged($group, $channel)');
            setState(() => channels = {...channels, group: channel});
          },
          hslBand: hslBand,
          onHslBandChanged: (band) {
            log('PhotoAdjustControls.onHslBandChanged($band)');
            setState(() => hslBand = band);
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoCurveEditor',
    group: 'Photos',
    build: (context, log) {
      // A gentle S: shadows down, highlights up.
      var curve = PhotoCurve(const [
        Offset.zero,
        Offset(0.25, 0.18),
        Offset(0.75, 0.82),
        Offset(1, 1),
      ]);
      return StatefulBuilder(
        builder: (context, setState) => PhotoCurveEditor(
          curve: curve,
          onChanged: (value) {
            log('PhotoCurveEditor.onChanged(${value.toJson()})');
            setState(() => curve = value);
          },
          onChangeEnd: () => log('PhotoCurveEditor.onChangeEnd'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoHslPanel',
    group: 'Photos',
    build: (context, log) {
      // Blue skies deepened, greens turned a little toward yellow.
      var values = const {
        PhotoColorBand.blue: PhotoHsl(saturation: 0.3, luminance: -0.4),
        PhotoColorBand.green: PhotoHsl(hue: -0.2),
      };
      var band = PhotoColorBand.blue;
      return StatefulBuilder(
        builder: (context, setState) => PhotoHslPanel(
          values: values,
          band: band,
          onBandChanged: (value) {
            log('PhotoHslPanel.onBandChanged($value)');
            setState(() => band = value);
          },
          onChanged: (b, hsl) {
            log('PhotoHslPanel.onChanged($b, ${hsl.toJson()})');
            setState(() => values = {...values, b: hsl});
          },
          onChangeEnd: () => log('PhotoHslPanel.onChangeEnd'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoAdjustQuickActions',
    group: 'Photos',
    build: (context, log) {
      // Auto's levels for a dim photo with a blue cast.
      final auto = const PhotoAdjustments()
          .withLevel(
            PhotoChannel.rgb,
            const PhotoLevel(black: 0.2, white: 0.75, gamma: 1.22),
          )
          .withLevel(PhotoChannel.blue, const PhotoLevel(gamma: 0.82));
      var on = false;
      var copied = false;
      return StatefulBuilder(
        builder: (context, setState) => PhotoAdjustQuickActions(
          autoOn: on,
          autoValues: auto,
          onAuto: () {
            log('PhotoAdjustQuickActions.onAuto');
            setState(() => on = !on);
          },
          onCopy: () {
            log('PhotoAdjustQuickActions.onCopy');
            setState(() => copied = true);
          },
          // Nothing copied yet: Paste edits is off.
          onPaste: copied ? () => log('PhotoAdjustQuickActions.onPaste') : null,
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoEditHistoryBar',
    group: 'Photos',
    build: (context, log) {
      var showing = false;
      return StatefulBuilder(
        builder: (context, setState) => PhotoEditHistoryBar(
          onUndo: () => log('PhotoEditHistoryBar.onUndo'),
          // Nothing undone yet: Redo is off.
          onRedo: null,
          showingOriginal: showing,
          onShowOriginalChanged: (value) {
            log('PhotoEditHistoryBar.onShowOriginalChanged($value)');
            setState(() => showing = value);
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoEditHistoryList',
    group: 'Photos',
    build: (context, log) {
      var current = 2;
      return StatefulBuilder(
        builder: (context, setState) => PhotoEditHistoryList(
          steps: const ['Start', 'Shadows +30', 'Preset Warm', 'Tint -5'],
          currentIndex: current,
          onSelect: (index) {
            log('PhotoEditHistoryList.onSelect($index)');
            setState(() => current = index);
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoPresetList',
    group: 'Photos',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PhotoPresetList(
          presets: _galleryPresets,
          onSave: () => log('PhotoPresetList.onSave'),
          onApply: (p) => log('PhotoPresetList.onApply(${p.name})'),
          onRename: (p) => log('PhotoPresetList.onRename(${p.name})'),
          onDelete: (p) => log('PhotoPresetList.onDelete(${p.name})'),
        ),
        // None saved yet, and nothing set to save.
        PhotoPresetList(
          presets: const [],
          onSave: null,
          onApply: (_) {},
          onRename: (_) {},
          onDelete: (_) {},
        ),
        // Still loading.
        PhotoPresetList(
          presets: const [],
          isLoading: true,
          onSave: null,
          onApply: (_) {},
          onRename: (_) {},
          onDelete: (_) {},
        ),
        // Failed to load.
        PhotoPresetList(
          presets: const [],
          error: "Couldn't load your presets.",
          onSave: null,
          onApply: (_) {},
          onRename: (_) {},
          onDelete: (_) {},
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoEditShortcuts',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 120,
      child: PhotoEditShortcuts(
        onUndo: () => log('PhotoEditShortcuts.onUndo'),
        onRedo: () => log('PhotoEditShortcuts.onRedo'),
        onToggleOriginal: () => log('PhotoEditShortcuts.onToggleOriginal'),
        child: const Center(
          child: Text(r'Press Ctrl+Z, Ctrl+Shift+Z or \ here'),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoApplyPresetPicker',
    group: 'Photos',
    build: (context, log) {
      String? chosen;
      var asCopies = false;
      return StatefulBuilder(
        builder: (context, setState) => PhotoApplyPresetPicker(
          photoCount: 12,
          presets: _galleryPresets,
          selectedId: chosen,
          asCopies: asCopies,
          onSelected: (id) {
            log('PhotoApplyPresetPicker.onSelected($id)');
            setState(() => chosen = id);
          },
          onAsCopiesChanged: (value) {
            log('PhotoApplyPresetPicker.onAsCopiesChanged($value)');
            setState(() => asCopies = value);
          },
          onCancel: () => log('PhotoApplyPresetPicker.onCancel'),
          onApply: chosen == null
              ? null
              : () => log('PhotoApplyPresetPicker.onApply($chosen, $asCopies)'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoPasteEditsDialog',
    group: 'Photos',
    build: (context, log) {
      var asCopies = false;
      return StatefulBuilder(
        builder: (context, setState) => PhotoPasteEditsDialog(
          photoCount: 50,
          asCopies: asCopies,
          onAsCopiesChanged: (value) {
            log('PhotoPasteEditsDialog.onAsCopiesChanged($value)');
            setState(() => asCopies = value);
          },
          onCancel: () => log('PhotoPasteEditsDialog.onCancel'),
          onPaste: () => log('PhotoPasteEditsDialog.onPaste($asCopies)'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'PhotoAdjustPreview',
    group: 'Photos',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // A preview showing while a newer one is drawn.
        SizedBox(
          height: 160,
          child: PhotoAdjustPreview(image: _gallerySlide, isUpdating: true),
        ),
        // The first preview still on its way.
        const SizedBox(height: 80, child: PhotoAdjustPreview(image: null)),
        // A preview that could not be drawn.
        const SizedBox(
          height: 80,
          child: PhotoAdjustPreview(
            image: null,
            error: "Couldn't show the photo. Try again.",
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'HdrBadge',
    group: 'Photos',
    build: (context, log) => Container(
      width: 300,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.topLeft,
      padding: const EdgeInsets.all(4),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          // The toggle on and off, then the mark alone for a screen that
          // shows the photo in SDR only.
          HdrBadge(on: true, onToggle: () => log('HdrBadge.onToggle (on)')),
          HdrBadge(on: false, onToggle: () => log('HdrBadge.onToggle (off)')),
          const HdrBadge(unavailableMessage: 'This screen shows it in SDR.'),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoGeometryCanvas',
    group: 'Photos',
    // With the controls under it, over a drawn grid. The Quark draws the
    // corrected preview in the app; here the grid stays as drawn.
    build: (context, log) => PhotoGeometryDemo(log: log),
  ),
  GalleryEntry(
    name: 'PhotoGeometryControls',
    group: 'Photos',
    build: (context, log) => Column(
      children: [
        PhotoGeometryControls(
          geometry: const PhotoGeometry(vertical: 0.4),
          tool: PhotoGeometryTool.perspective,
          onToolChanged: (t) => log('PhotoGeometryControls.onToolChanged $t'),
          onChanged: (g) =>
              log('PhotoGeometryControls.onChanged ${g.toJson()}'),
        ),
        const SizedBox(height: 16),
        // Lens, with the crop on.
        PhotoGeometryControls(
          geometry: const PhotoGeometry(distortion: 0.3, cropToClean: true),
          tool: PhotoGeometryTool.lens,
          onToolChanged: (t) => log('PhotoGeometryControls.onToolChanged $t'),
          onChanged: (g) =>
              log('PhotoGeometryControls.onChanged ${g.toJson()}'),
        ),
        const SizedBox(height: 16),
        // Lens, with an automatic lensfun profile matched.
        PhotoGeometryControls(
          geometry: const PhotoGeometry(
            lensProfile: PhotoLensProfile(
              name: 'Canon EF 16-35mm f/2.8L USM',
              distortion: PhotoLensDistortion(
                model: PhotoLensDistortionModel.ptlens,
                a: 0.016,
                b: -0.032,
                c: -0.028,
                scale: 1.8027756377319946,
              ),
            ),
          ),
          matchedLensProfile: const PhotoLensProfile(
            name: 'Canon EF 16-35mm f/2.8L USM',
            distortion: PhotoLensDistortion(
              model: PhotoLensDistortionModel.ptlens,
              a: 0.016,
              b: -0.032,
              c: -0.028,
              scale: 1.8027756377319946,
            ),
          ),
          tool: PhotoGeometryTool.lens,
          onToolChanged: (t) => log('PhotoGeometryControls.onToolChanged $t'),
          onChanged: (g) =>
              log('PhotoGeometryControls.onChanged ${g.toJson()}'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoMarkupCanvas',
    group: 'Photos',
    // The canvas and the controls together: draw with each tool, erase a
    // mark, undo and redo.
    build: (context, log) => PhotoMarkupDemo(log: log),
  ),
  GalleryEntry(
    name: 'PhotoMarkupControls',
    group: 'Photos',
    build: (context, log) => Column(
      children: [
        PhotoMarkupControls(
          tool: PhotoMarkupTool.highlighter,
          color: PhotoMarkupMark.palette[1],
          width: 0.02,
          onToolChanged: (t) => log('PhotoMarkupControls.onToolChanged $t'),
          onColorChanged: (c) => log('PhotoMarkupControls.onColorChanged $c'),
          onWidthChanged: (w) => log('PhotoMarkupControls.onWidthChanged $w'),
          onUndo: () => log('PhotoMarkupControls.onUndo'),
        ),
        const SizedBox(height: 16),
        // The eraser: no color or width.
        PhotoMarkupControls(
          tool: PhotoMarkupTool.eraser,
          color: PhotoMarkupMark.palette.first,
          width: PhotoMarkupMark.defaultWidth,
          onToolChanged: (t) => log('PhotoMarkupControls.onToolChanged $t'),
          onColorChanged: (c) => log('PhotoMarkupControls.onColorChanged $c'),
          onWidthChanged: (w) => log('PhotoMarkupControls.onWidthChanged $w'),
        ),
        const SizedBox(height: 16),
        // The text tool: a text size slider in place of the width.
        PhotoMarkupControls(
          tool: PhotoMarkupTool.text,
          color: PhotoMarkupMark.palette.last,
          width: PhotoMarkupMark.defaultWidth,
          textSize: 0.06,
          onToolChanged: (t) => log('PhotoMarkupControls.onToolChanged $t'),
          onColorChanged: (c) => log('PhotoMarkupControls.onColorChanged $c'),
          onWidthChanged: (w) => log('PhotoMarkupControls.onWidthChanged $w'),
          onTextSizeChanged: (v) =>
              log('PhotoMarkupControls.onTextSizeChanged $v'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoMarkupTextDialog',
    group: 'Photos',
    // A box that exists: clear the field and Done becomes Remove.
    build: (context, log) => PhotoMarkupTextDialog(
      initialText: 'Front door',
      onSubmit: (text) => log('PhotoMarkupTextDialog.onSubmit "$text"'),
      onCancel: () => log('PhotoMarkupTextDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'PhotoSignaturePad',
    group: 'Photos',
    build: (context, log) => Column(
      children: [
        // Draw a signature and save it.
        PhotoSignaturePad(
          onSave: (s) =>
              log('PhotoSignaturePad.onSave ${s.strokes.length} strokes'),
          onCancel: () => log('PhotoSignaturePad.onCancel'),
        ),
        const SizedBox(height: 16),
        // Saving, after a refusal.
        PhotoSignaturePad(
          isSaving: true,
          error: "Couldn't save your signature.",
          onSave: (_) => log('PhotoSignaturePad.onSave'),
          onCancel: () => log('PhotoSignaturePad.onCancel'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoRetouchCanvas',
    group: 'Photos',
    // The canvas and the controls together: draw on the sign to hide its
    // number, tap an area to pick it.
    build: (context, log) => PhotoRetouchDemo(log: log),
  ),
  GalleryEntry(
    name: 'PhotoRetouchControls',
    group: 'Photos',
    build: (context, log) => PhotoRetouchControls(
      effect: PhotoRetouchEffect.blur,
      shape: PhotoRetouchShape.ellipse,
      strength: 0.3,
      onEffectChanged: (e) => log('PhotoRetouchControls.onEffectChanged $e'),
      onShapeChanged: (s) => log('PhotoRetouchControls.onShapeChanged $s'),
      onStrengthChanged: (v) =>
          log('PhotoRetouchControls.onStrengthChanged $v'),
      onUndo: () => log('PhotoRetouchControls.onUndo'),
      onRemoveSelected: () => log('PhotoRetouchControls.onRemoveSelected'),
    ),
  ),
  GalleryEntry(
    name: 'PhotoExportForm',
    group: 'Photos',
    build: (context, log) {
      var settings = const PhotoExportSettings();
      String? folder;
      return StatefulBuilder(
        builder: (context, setState) => SingleChildScrollView(
          child: PhotoExportForm(
            settings: settings,
            photoCount: 3,
            folderName: folder,
            unavailableFormats: const {
              PhotoExportFormat.webp: "The Quark can't save this format yet.",
              PhotoExportFormat.avif: "The Quark can't save this format yet.",
              PhotoExportFormat.heic: "The Quark can't save this format yet.",
            },
            onChanged: (next) {
              log('PhotoExportForm.onChanged');
              setState(() => settings = next);
            },
            onChooseFolder: () {
              log('PhotoExportForm.onChooseFolder');
              setState(() {
                folder = 'For Mom';
                settings = settings.copyWith(
                  destination: PhotoExportDestination.folder,
                );
              });
            },
            onExport: () => log('PhotoExportForm.onExport'),
            onCancel: () => log('PhotoExportForm.onCancel'),
          ),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'CollageCanvas',
    group: 'Photos',
    // The entry holds what the collage editor's controller would: which
    // photo is in which tile, and each tile's crop. Drag to pan, scroll or
    // pinch to zoom, and long-press a tile to drop it on another.
    build: (context, log) {
      const colors = [
        Color(0xFFE57373),
        Color(0xFF81C784),
        Color(0xFF64B5F6),
        Color(0xFFFFD54F),
      ];
      const aspects = [1.0, 4 / 3, 3 / 4, 16 / 9];
      var order = [0, 1, 2, 3];
      var crops = List.filled(4, CollageCrop.cover);
      final layout = CollageLayout.all.firstWhere((l) => l.id == 'four_grid');
      return StatefulBuilder(
        builder: (context, setState) => SizedBox(
          width: 320,
          height: 320,
          child: CollageCanvas(
            aspect: 1,
            layout: layout,
            photoAspects: [for (final i in order) aspects[i]],
            crops: crops,
            borderFraction: .02,
            borderColor: const Color(0xFFFFFFFF),
            imageBuilder: (context, i) => DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [colors[order[i]], const Color(0xFF263238)],
                ),
              ),
              child: Center(child: Text('Photo ${order[i] + 1}')),
            ),
            onCropChanged: (i, crop) {
              log('CollageCanvas.onCropChanged($i)');
              setState(() => crops = [...crops]..[i] = crop);
            },
            onSwap: (from, to) {
              log('CollageCanvas.onSwap($from, $to)');
              setState(() {
                order = [...order];
                final photo = order[from];
                order[from] = order[to];
                order[to] = photo;
                crops = [...crops]
                  ..[from] = CollageCrop.cover
                  ..[to] = CollageCrop.cover;
              });
            },
          ),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'CollageControls',
    group: 'Photos',
    build: (context, log) {
      var layout = CollageLayout.all.first;
      var aspect = CollageAspect.square;
      var border = .02;
      var color = const Color(0xFFFFFFFF);
      return StatefulBuilder(
        builder: (context, setState) => CollageControls(
          layouts: CollageLayout.forPhotos(9),
          layout: layout,
          onLayoutChanged: (value) {
            log('CollageControls.onLayoutChanged(${value.id})');
            setState(() => layout = value);
          },
          aspect: aspect,
          onAspectChanged: (value) {
            log('CollageControls.onAspectChanged(${value.id})');
            setState(() => aspect = value);
          },
          borderFraction: border,
          onBorderChanged: (value) => setState(() => border = value),
          borderColors: const [
            (color: Color(0xFFFFFFFF), label: 'White'),
            (color: Color(0xFF000000), label: 'Black'),
            (color: Color(0xFFF5EBDD), label: 'Cream'),
          ],
          borderColor: color,
          onBorderColorChanged: (value) {
            log('CollageControls.onBorderColorChanged');
            setState(() => color = value);
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'AnimationControls',
    group: 'Photos',
    build: (context, log) {
      var order = List.generate(8, (i) => i);
      var delay = const Duration(milliseconds: 500);
      var bounce = false;
      return StatefulBuilder(
        builder: (context, setState) => AnimationControls(
          frameCount: order.length,
          frameBuilder: (context, i) => ColoredBox(
            color: Color.lerp(
              const Color(0xFF64B5F6),
              const Color(0xFFE57373),
              order[i] / 7,
            )!,
            child: Center(child: Text('${order[i] + 1}')),
          ),
          onReorder: (from, to) {
            log('AnimationControls.onReorder($from, $to)');
            setState(() {
              order = [...order];
              order.insert(to, order.removeAt(from));
            });
          },
          frameDelay: delay,
          onFrameDelayChanged: (value) => setState(() => delay = value),
          bounce: bounce,
          onBounceChanged: (value) {
            log('AnimationControls.onBounceChanged($value)');
            setState(() => bounce = value);
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'AnimationPreview',
    group: 'Photos',
    build: (context, log) {
      Widget frame(BuildContext context, int i) => SizedBox(
        width: 160,
        height: 120,
        child: ColoredBox(
          color: Color.lerp(
            const Color(0xFF64B5F6),
            const Color(0xFFE57373),
            i / 4,
          )!,
          child: Center(child: Text('Photo ${i + 1}')),
        ),
      );
      return Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 240,
              child: AnimationPreview(
                frameCount: 5,
                frameDelay: const Duration(milliseconds: 400),
                bounce: true,
                aspect: 4 / 3,
                frameBuilder: frame,
              ),
            ),
          ),
          const SizedBox(width: 16),
          // Reduced motion: paused on the first photo until Play.
          Expanded(
            child: SizedBox(
              height: 240,
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: AnimationPreview(
                  frameCount: 5,
                  frameDelay: const Duration(milliseconds: 400),
                  bounce: false,
                  aspect: 4 / 3,
                  frameBuilder: frame,
                ),
              ),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'LiveBadge',
    group: 'Photos',
    build: (context, log) => Container(
      width: 300,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.topLeft,
      padding: const EdgeInsets.all(4),
      child: const Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          // The thumbnail chip, then the viewer badge loading, ready, and
          // disabled for a live video that cannot play, and one whose
          // motion the Quark could not read.
          LiveBadge(),
          LiveBadge(ready: false),
          LiveBadge(ready: true),
          LiveBadge(
            ready: false,
            unavailableMessage: "This browser can't play this Live Photo.",
          ),
          LiveBadge(ready: false, error: "This video can't be played."),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'LiveFrameStrip',
    group: 'Photos',
    // A three-second clip at 30 fps. The tiles are colored placeholders, the
    // first two still loading; the lower strip is the same under reduced
    // motion, and the bottom one is loading.
    build: (context, log) {
      const duration = Duration(seconds: 3);
      const frames = 90;
      var position = const Duration(milliseconds: 1500);
      return StatefulBuilder(
        builder: (context, setState) {
          void moveTo(Duration at, String event) {
            log('LiveFrameStrip: $event($at)');
            setState(() => position = at);
          }

          Widget strip({bool isLoading = false}) => LiveFrameStrip(
            duration: duration,
            frameCount: frames,
            position: position,
            keyPosition: const Duration(milliseconds: 1500),
            originalPosition: const Duration(milliseconds: 1500),
            isLoading: isLoading,
            tileBuilder: (context, index, count) => index < 2
                ? null
                : ColoredBox(
                    color: HSVColor.fromAHSV(
                      1,
                      360 * index / count,
                      0.4,
                      0.8,
                    ).toColor(),
                    child: const SizedBox(width: 40, height: 56),
                  ),
            onScrub: (at) => moveTo(at, 'onScrub'),
            onScrubEnd: (at) => moveTo(at, 'onScrubEnd'),
            onStep: (delta) {
              log('LiveFrameStrip: onStep($delta)');
              final frame = LiveFrameStrip.frameAt(position, duration, frames);
              setState(
                () => position = LiveFrameStrip.timeOfFrame(
                  (frame + delta).clamp(0, frames - 1),
                  duration,
                  frames,
                ),
              );
            },
            onSubmit: () => log('LiveFrameStrip: onSubmit'),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              strip(),
              const SizedBox(height: 16),
              MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: strip(),
              ),
              const SizedBox(height: 16),
              strip(isLoading: true),
            ],
          );
        },
      );
    },
  ),

  GalleryEntry(
    name: 'PhotoClipControls',
    group: 'Photos',
    build: (context, log) => Container(
      width: 320,
      height: 120,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.center,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          // Stopped with sound, playing muted, and a clip still loading.
          PhotoClipControls(
            playing: false,
            muted: false,
            onPlayToggle: () => log('onPlayToggle'),
            onMuteToggle: () => log('onMuteToggle'),
          ),
          PhotoClipControls(
            playing: true,
            muted: true,
            onPlayToggle: () => log('onPlayToggle'),
            onMuteToggle: () => log('onMuteToggle'),
          ),
          PhotoClipControls(
            playing: false,
            muted: false,
            onPlayToggle: null,
            onMuteToggle: () => log('onMuteToggle'),
          ),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'PanoramaBadge',
    group: 'Photos',
    build: (context, log) => Container(
      width: 420,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.topLeft,
      padding: const EdgeInsets.all(4),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          // The two thumbnail chips, then the viewer control looking around
          // (with and without phone motion) and showing the plain image.
          const PanoramaBadge(kind: PanoramaKind.panorama),
          const PanoramaBadge(kind: PanoramaKind.sphere),
          PanoramaBadge(
            kind: PanoramaKind.sphere,
            onViewFlatChanged: (flat) => log('onViewFlatChanged($flat)'),
            onMotionLookChanged: (on) => log('onMotionLookChanged($on)'),
          ),
          PanoramaBadge(
            kind: PanoramaKind.sphere,
            motionLook: true,
            onViewFlatChanged: (flat) => log('onViewFlatChanged($flat)'),
            onMotionLookChanged: (on) => log('onMotionLookChanged($on)'),
          ),
          PanoramaBadge(
            kind: PanoramaKind.panorama,
            viewFlat: true,
            onViewFlatChanged: (flat) => log('onViewFlatChanged($flat)'),
          ),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'PanoramaView',
    group: 'Photos',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        // Flinging keeps it sliding; under reduced motion it stops where the
        // drag ends.
        for (final reduce in [false, true])
          MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
            child: SizedBox(
              width: 320,
              height: 120,
              child: PanoramaView(
                image: ResizeImage(
                  MemoryImage(_gallerySlide),
                  width: 1200,
                  height: 120,
                ),
                semanticLabel: 'A panorama of colored squares',
              ),
            ),
          ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'SphereView',
    group: 'Photos',
    build: (context, log) => Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        // A drag that ends moving keeps turning; under reduced motion it
        // stops where the drag ends.
        for (final reduce in [false, true])
          MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
            child: SizedBox(
              width: 320,
              height: 240,
              child: SphereView(
                image: MemoryImage(_gallerySlide),
                semanticLabel: 'A 360 photo of colored squares',
              ),
            ),
          ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'VideoBadge',
    group: 'Photos',
    build: (context, log) => Container(
      width: 240,
      height: 120,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.bottomLeft,
      padding: const EdgeInsets.all(4),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          // Under an hour, past one, and a length the Quark could not read.
          VideoBadge(duration: Duration(seconds: 42)),
          VideoBadge(duration: Duration(hours: 1, minutes: 2, seconds: 3)),
          VideoBadge(),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'SharedLibraryBadge',
    group: 'Photos',
    build: (context, log) => Container(
      width: 300,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.topLeft,
      padding: const EdgeInsets.all(4),
      child: const SharedLibraryBadge(),
    ),
  ),
  GalleryEntry(
    name: 'GuestUploadBadge',
    group: 'Photos',
    build: (context, log) => Container(
      width: 300,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.topLeft,
      padding: const EdgeInsets.all(4),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          GuestUploadBadge(),
          GuestUploadBadge(guestName: 'Aunt Linda'),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoCommentBadge',
    group: 'Photos',
    build: (context, log) => Container(
      width: 300,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.topLeft,
      padding: const EdgeInsets.all(4),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          PhotoCommentBadge(count: 1),
          PhotoCommentBadge(count: 12, hasNew: true),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoCommentsPanel',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 420,
      child: PhotoCommentsPanel(
        comments: const [
          PhotoCommentEntry(
            id: 1,
            author: 'grandma',
            text: "Look at the dog's face!",
            timeLabel: 'Yesterday, 3:40 PM',
            canDelete: true,
          ),
          PhotoCommentEntry(
            id: 2,
            author: 'alice',
            text: 'He knew exactly what he was doing.',
            timeLabel: 'Today, 9:05 AM',
            edited: true,
            canEdit: true,
            canDelete: true,
          ),
        ],
        reactions: const [
          PhotoReactionEntry(
            username: 'grandma',
            kind: PhotoReactionKind.heart,
          ),
          PhotoReactionEntry(username: 'bob', kind: PhotoReactionKind.heart),
          PhotoReactionEntry(username: 'alice', kind: PhotoReactionKind.smile),
        ],
        myReaction: PhotoReactionKind.smile,
        onSend: (text) => log('PhotoCommentsPanel.onSend($text)'),
        onEdit: (comment, text) =>
            log('PhotoCommentsPanel.onEdit(${comment.id}, $text)'),
        onDelete: (comment) =>
            log('PhotoCommentsPanel.onDelete(${comment.id})'),
        onReact: (kind) => log('PhotoCommentsPanel.onReact(${kind?.label})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'StackBadge',
    group: 'Photos',
    build: (context, log) => Container(
      width: 280,
      height: 120,
      color: const Color(0xFF7C8AA0),
      alignment: Alignment.bottomLeft,
      padding: const EdgeInsets.all(4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          // A folded burst, a folded RAW+JPEG pair, and an open burst.
          StackBadge(
            kind: PhotoStackKind.burst,
            count: 20,
            onTap: () => log('StackBadge.onTap(burst)'),
          ),
          StackBadge(
            kind: PhotoStackKind.raw,
            count: 2,
            onTap: () => log('StackBadge.onTap(pair)'),
          ),
          StackBadge(
            kind: PhotoStackKind.burst,
            count: 20,
            expanded: true,
            onTap: () => log('StackBadge.onTap(open)'),
          ),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'PhotoGridTile',
    group: 'Photos',
    build: (context, log) => Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final (label, item, selectionMode, selected) in const [
          ('plain', PhotoItem(id: 'p1', name: 'beach.jpg'), false, false),
          (
            'favorite, live',
            PhotoItem(
              id: 'p2',
              name: 'wave.heic',
              isFavorite: true,
              hasLiveVideo: true,
            ),
            false,
            false,
          ),
          (
            'video',
            PhotoItem(
              id: 'p5',
              name: 'surf.mp4',
              isVideo: true,
              duration: Duration(seconds: 42),
            ),
            false,
            false,
          ),
          (
            'burst',
            PhotoItem(
              id: 'p6',
              name: 'IMG_0001.JPG',
              stackCount: 15,
              stackKind: PhotoStackKind.burst,
            ),
            false,
            false,
          ),
          (
            'RAW+JPEG',
            PhotoItem(
              id: 'p7',
              name: 'DSC_0412.JPG',
              stackCount: 2,
              stackKind: PhotoStackKind.raw,
            ),
            false,
            false,
          ),
          (
            'panorama, favorite',
            PhotoItem(
              id: 'p8',
              name: 'PANO_0031.jpg',
              isFavorite: true,
              projection: PanoramaKind.panorama,
            ),
            false,
            false,
          ),
          (
            'shared library, favorite',
            PhotoItem(
              id: 'p10',
              name: 'lake.jpg',
              isFavorite: true,
              inSharedLibrary: true,
            ),
            false,
            false,
          ),
          (
            '360 photo, selecting',
            PhotoItem(
              id: 'p9',
              name: 'PXL_sphere.jpg',
              projection: PanoramaKind.sphere,
            ),
            true,
            false,
          ),
          ('unselected', PhotoItem(id: 'p3', name: 'dune.jpg'), true, false),
          ('selected', PhotoItem(id: 'p4', name: 'pier.jpg'), true, true),
        ])
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: 120,
                child: PhotoGridTile(
                  item: item,
                  selectionMode: selectionMode,
                  isSelected: selected,
                  thumbnailBuilder: (context, photo) =>
                      const ColoredBox(color: Color(0xFF7C8AA0)),
                  onTap: () => log('PhotoGridTile.onTap(${item.id})'),
                  onLongPress: () =>
                      log('PhotoGridTile.onLongPress(${item.id})'),
                  onDoubleTap: () =>
                      log('PhotoGridTile.onDoubleTap(${item.id})'),
                  onMenu: selectionMode
                      ? null
                      : (_) => log('PhotoGridTile.onMenu(${item.id})'),
                  onStackTap: () => log('PhotoGridTile.onStackTap(${item.id})'),
                ),
              ),
              const SizedBox(height: 4),
              Text(label, style: const TextStyle(fontSize: 11)),
            ],
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'TrashedPhotoGrid',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 420,
      child: CustomScrollView(
        slivers: [
          TrashedPhotoGrid(
            photos: [
              for (var i = 0; i < 7; i++)
                TrashedPhotoItem(
                  id: 't$i',
                  name: 'photo_$i.jpg',
                  deletedDaysAgo: i * 3,
                  daysLeft: i == 6 ? null : 30 - i * 3,
                ),
            ],
            crossAxisCount: 4,
            busyIds: const {'t2'},
            emptyState: const Center(child: Text('Nothing deleted')),
            thumbnailBuilder: (context, photo) =>
                const ColoredBox(color: Color(0xFF7C8AA0)),
            onRestore: (id) => log('TrashedPhotoGrid.onRestore($id)'),
            onDeleteForever: (id) =>
                log('TrashedPhotoGrid.onDeleteForever($id)'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoGrid',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 420,
      child: CustomScrollView(
        slivers: [
          PhotoGrid(
            photos: [
              for (var i = 0; i < 14; i++)
                PhotoItem(
                  id: 'p$i',
                  name: 'photo_$i.jpg',
                  isRemote: i % 5 != 4,
                  isFavorite: i % 4 == 1,
                  hasLiveVideo: i % 6 == 2,
                ),
            ],
            crossAxisCount: 4,
            hasMore: true,
            emptyState: const Center(child: Text('No photos yet')),
            thumbnailBuilder: (context, photo) =>
                const ColoredBox(color: Color(0xFF7C8AA0)),
            onTap: (i) => log('PhotoGrid.onTap($i)'),
            onLongPress: (i) => log('PhotoGrid.onLongPress($i)'),
            onDoubleTap: (i) => log('PhotoGrid.onDoubleTap($i)'),
            onMenu: (i, position) => log('PhotoGrid.onMenu($i)'),
            onRangeSelect: (i) => log('PhotoGrid.onRangeSelect($i)'),
            onDragSelectStart: () => log('PhotoGrid.onDragSelectStart()'),
            onDragSelectUpdate: (indices) =>
                log('PhotoGrid.onDragSelectUpdate($indices)'),
            onDragSelectEnd: () => log('PhotoGrid.onDragSelectEnd()'),
            onSelect: (i) => log('PhotoGrid.onSelect($i)'),
            onCarryStart: (ids) => log('PhotoGrid.onCarryStart($ids)'),
            onCarryEnd: () => log('PhotoGrid.onCarryEnd()'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoGrid (custom order)',
    group: 'Photos',
    // An album in its own order (#4194): drag a photo onto another, or hold
    // and drag on a phone. The grid only reports the move.
    build: (context, log) => SizedBox(
      height: 420,
      child: CustomScrollView(
        slivers: [
          PhotoGrid(
            photos: [
              for (var i = 0; i < 8; i++)
                PhotoItem(id: 'p$i', name: 'photo_$i.jpg'),
            ],
            crossAxisCount: 4,
            emptyState: const Center(child: Text('No photos yet')),
            thumbnailBuilder: (context, photo) => ColoredBox(
              color: Colors.primaries[photo.id.hashCode % 18].shade300,
              child: Center(child: Text(photo.name)),
            ),
            onTap: (i) => log('PhotoGrid.onTap($i)'),
            onLongPress: (i) => log('PhotoGrid.onLongPress($i)'),
            onMenu: (i, position) => log('PhotoGrid.onMenu($i)'),
            onReorder: (from, to) => log('PhotoGrid.onReorder($from, $to)'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoGrid (sections)',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 420,
      child: CustomScrollView(
        slivers: [
          PhotoGrid(
            photos: [
              for (var i = 0; i < 40; i++)
                PhotoItem(id: 's$i', name: 'photo_$i.jpg'),
            ],
            sections: const [
              PhotoGridSection(id: '2025-03', label: 'March 2025', count: 18),
              PhotoGridSection(id: '2025-02', label: 'February 2025', count: 7),
              PhotoGridSection(
                id: '2024-12',
                label: 'December 2024',
                count: 15,
              ),
            ],
            crossAxisCount: 4,
            emptyState: const Center(child: Text('No photos yet')),
            thumbnailBuilder: (context, photo) =>
                const ColoredBox(color: Color(0xFF7C8AA0)),
            onTap: (i) => log('PhotoGrid.onTap($i)'),
            onLongPress: (i) => log('PhotoGrid.onLongPress($i)'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoGrid (not loaded yet)',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 420,
      child: CustomScrollView(
        slivers: [
          PhotoGrid(
            photos: [
              for (var i = 0; i < 6; i++)
                PhotoItem(id: 'l$i', name: 'photo_$i.jpg'),
              for (var i = 6; i < 60; i++) PhotoItem.placeholder(id: 'slot$i'),
            ],
            sections: const [
              PhotoGridSection(
                id: '2025-03-15',
                label: 'Saturday, March 15, 2025',
                count: 6,
              ),
              PhotoGridSection(id: '2025-03', label: 'March 2025', count: 54),
            ],
            crossAxisCount: 4,
            emptyState: const Center(child: Text('No photos yet')),
            thumbnailBuilder: (context, photo) =>
                const ColoredBox(color: Color(0xFF7C8AA0)),
            onTap: (i) => log('PhotoGrid.onTap($i)'),
            onLongPress: (i) => log('PhotoGrid.onLongPress($i)'),
            onPlaceholderShown: (i) => log('PhotoGrid.onPlaceholderShown($i)'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoZoomView',
    group: 'Photos',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        PhotoTimelineDemo(log: log),
        const SizedBox(height: 24),
        const Text('Reduced motion: the levels swap without a transition'),
        const SizedBox(height: 8),
        PhotoTimelineDemo(log: log, reduceMotion: true),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoTimelineScrubber',
    group: 'Photos',
    build: (context, log) => PhotoTimelineDemo(log: log),
  ),
  GalleryEntry(
    name: 'PhotoYearsView',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 420,
      child: CustomScrollView(
        slivers: [
          PhotoYearsView(
            months: demoTimeline,
            crossAxisCount: 3,
            emptyState: const Center(child: Text('No photos yet')),
            thumbnailBuilder: demoThumbnail,
            onYearTap: (year, startIndex) =>
                log('PhotoYearsView.onYearTap($year, $startIndex)'),
            onYearShown: (year) => log('PhotoYearsView.onYearShown($year)'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoMonthsView',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 420,
      child: CustomScrollView(
        slivers: [
          PhotoMonthsView(
            months: demoTimeline,
            crossAxisCount: 6,
            emptyState: const Center(child: Text('No photos yet')),
            thumbnailBuilder: demoThumbnail,
            onMonthTap: (month) =>
                log('PhotoMonthsView.onMonthTap(${month.id})'),
            onMonthShown: (month) =>
                log('PhotoMonthsView.onMonthShown(${month.id})'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'DuplicateDeleteDialog',
    group: 'Photos',
    build: (context, log) => DuplicateDeleteDialog(
      photos: const [
        DuplicatePhotoItem(id: 'b', name: 'beach.jpg', location: 'Backups'),
        DuplicatePhotoItem(id: 'd', name: 'dog.jpg', location: 'USB · Edits'),
      ],
      body: 'They move to Trash. You can restore them for 30 days.',
      onConfirm: () => log('DuplicateDeleteDialog.onConfirm'),
      onCancel: () => log('DuplicateDeleteDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'DuplicateFormatButton',
    group: 'Photos',
    build: (context, log) => DuplicateFormatButton(
      formats: const ['HEIC', 'JPEG'],
      preferred: 'HEIC',
      onChanged: (f) => log('DuplicateFormatButton.onChanged($f)'),
    ),
  ),
  GalleryEntry(
    name: 'DuplicateGroupList',
    group: 'Photos',
    build: (context, log) =>
        SizedBox(height: 480, child: DuplicateGroupListDemo(log: log)),
  ),
  GalleryEntry(
    name: 'CleanupReviewList',
    group: 'Photos',
    build: (context, log) =>
        SizedBox(height: 560, child: CleanupReviewListDemo(log: log)),
  ),
  GalleryEntry(
    name: 'BackupDeviceList',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 520,
      child: BackupDeviceList(
        devices: [
          BackupDeviceItem(
            id: 'phone',
            name: 'iPhone or iPad',
            status: BackupDeviceStatus.newerOnDevice,
            isThisDevice: true,
            photoCount: 812,
            lastCopiedAt: DateTime(2026, 11, 2),
            newestPhotoAt: DateTime(2026, 11, 1),
            libraryCount: 1240,
            libraryCheckedAt: DateTime(2026, 12, 1),
          ),
          BackupDeviceItem(
            id: 'tablet',
            name: 'Android phone or tablet',
            status: BackupDeviceStatus.stale,
            photoCount: 96,
            lastCopiedAt: DateTime(2026, 6, 14),
          ),
          BackupDeviceItem(
            id: 'browser',
            name: 'Web browser',
            status: BackupDeviceStatus.cannotCheck,
            photoCount: 14,
            lastCopiedAt: DateTime(2026, 11, 28),
          ),
        ],
        onForget: (id) => log('BackupDeviceList.onForget($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'BackupStatusBanner',
    group: 'Photos',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        BackupStatusBanner(
          headline: 'All 4,212 photos on this phone are safe · 2 hours ago',
          tone: BackupStatusTone.safe,
          onTap: () => log('BackupStatusBanner.onTap(safe)'),
        ),
        BackupStatusBanner(
          headline: '38 not yet on your Quark',
          tone: BackupStatusTone.warning,
          pendingLabel: '38 not yet',
          onTap: () => log('BackupStatusBanner.onTap(pending)'),
          onTapPending: () => log('BackupStatusBanner.onTapPending'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'BackupStatusCard',
    group: 'Photos',
    build: (context, log) => BackupStatusCard(
      device: const BackupStatusDeviceItem(
        id: 'moms-iphone',
        name: "Mom's iPhone",
        headline: '38 not yet on your Quark',
        detail: '4,212 of 4,250 photos on this phone are safe.',
        tone: BackupStatusTone.warning,
        isThisDevice: true,
        pendingLabel: '38 not yet',
        facts: ['Last backed up 2 hours ago', 'Newest photo: Oct 18, 2026'],
        canBackUpNow: true,
      ),
      onTapPending: () => log('BackupStatusCard.onTapPending'),
      onBackUpNow: () => log('BackupStatusCard.onBackUpNow'),
      onForget: () => log('BackupStatusCard.onForget'),
    ),
  ),
  GalleryEntry(
    name: 'BackupStatusLibraryCard',
    group: 'Photos',
    build: (context, log) => BackupStatusLibraryCard(
      library: const BackupStatusLibraryItem(
        id: 'shared-album-1',
        name: 'Summer trip',
        kindLabel: 'Shared album',
        headline: '12 not yet on your Quark',
        detail: '248 of 260 photos are safe · Shared by bob',
        tone: BackupStatusTone.warning,
        pendingLabel: '12 not yet',
      ),
      onTap: () => log('BackupStatusLibraryCard.onTap'),
    ),
  ),
  GalleryEntry(
    name: 'BackupStatusNotYetList',
    group: 'Photos',
    build: (context, log) => BackupStatusNotYetList(
      items: const [
        BackupStatusNotYetItem(
          id: 'asset-1',
          title: 'IMG_4812.HEIC',
          reason: 'Waiting for Wi-Fi',
          libraryName: 'Personal library',
        ),
        BackupStatusNotYetItem(
          id: 'asset-2',
          title: 'IMG_4815.JPG',
          reason: 'File changed since upload',
          libraryName: 'Summer trip',
        ),
      ],
      onRetryItem: (id) => log('BackupStatusNotYetList.onRetryItem($id)'),
      onRetryAll: () => log('BackupStatusNotYetList.onRetryAll'),
    ),
  ),
  GalleryEntry(
    name: 'BackupStatusList',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 520,
      child: BackupStatusList(
        progressMessage: 'Checking 12,000 of 100,000 photos…',
        progressValue: 0.12,
        libraries: const [
          BackupStatusLibraryItem(
            id: 'personal',
            name: 'Personal library',
            kindLabel: 'Personal library',
            headline: 'All 3,120 photos are safe',
            tone: BackupStatusTone.safe,
          ),
          BackupStatusLibraryItem(
            id: 'album:1',
            name: 'Summer trip',
            kindLabel: 'Shared album',
            headline: '2 not yet on your Quark',
            tone: BackupStatusTone.warning,
            pendingLabel: '2 not yet',
          ),
        ],
        notYetItems: const [
          BackupStatusNotYetItem(
            id: 'asset-1',
            title: 'IMG_4812.HEIC',
            reason: 'Waiting for Wi-Fi',
            libraryName: 'Summer trip',
          ),
          BackupStatusNotYetItem(
            id: 'asset-2',
            title: 'IMG_4815.JPG',
            reason: 'File changed since upload',
            libraryName: 'Summer trip',
          ),
        ],
        devices: const [
          BackupStatusDeviceItem(
            id: 'this-phone',
            name: "Mom's iPhone",
            headline: 'All 4,212 photos on this phone are safe',
            detail: 'Last backed up 2 hours ago.',
            tone: BackupStatusTone.safe,
            isThisDevice: true,
            facts: ['4,212 photos and videos on this phone are safe'],
          ),
          BackupStatusDeviceItem(
            id: 'dads-pixel',
            name: "Dad's Pixel",
            headline: "Dad's Pixel: 38 not yet on your Quark",
            detail: '4,174 of 4,212 photos on this phone are safe.',
            tone: BackupStatusTone.warning,
            pendingLabel: '38 not yet',
            facts: ['Checked 3 hours ago'],
          ),
        ],
        onSelectLibrary: (id) => log('BackupStatusList.onSelectLibrary($id)'),
        onRetryItem: (id) => log('BackupStatusList.onRetryItem($id)'),
        onRetryNotYetAll: () => log('BackupStatusList.onRetryNotYetAll'),
        onTapPending: (id) => log('BackupStatusList.onTapPending($id)'),
        onForget: (id) => log('BackupStatusList.onForget($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoStorageSummary',
    group: 'Photos',
    build: (context, log) => PhotoStorageSummary(
      drives: const [
        MediaUsageItem(
          id: 'internal',
          label: 'Internal storage',
          photoBytes: 10 << 30,
          photoCount: 4200,
          videoBytes: 30 << 30,
          videoCount: 85,
        ),
        MediaUsageItem(
          id: 'usb',
          label: 'Backup drive',
          photoBytes: 2 << 30,
          photoCount: 900,
        ),
      ],
      accounts: const [
        AccountUsageItem(
          id: 'alice',
          name: 'alice',
          drives: [
            MediaUsageItem(
              id: 'internal',
              label: 'Internal storage',
              photoBytes: 6 << 30,
              photoCount: 3000,
              videoBytes: 20 << 30,
              videoCount: 60,
            ),
          ],
        ),
        AccountUsageItem(
          id: 'bob',
          name: 'bob',
          drives: [
            MediaUsageItem(
              id: 'internal',
              label: 'Internal storage',
              photoBytes: 4 << 30,
              photoCount: 1200,
              videoBytes: 10 << 30,
              videoCount: 25,
            ),
          ],
        ),
      ],
      trashBytes: 2 << 30,
      onOpenTrash: () => log('PhotoStorageSummary.onOpenTrash'),
      onOpenDuplicates: () => log('PhotoStorageSummary.onOpenDuplicates'),
      onOpenCleanup: () => log('PhotoStorageSummary.onOpenCleanup'),
    ),
  ),
  GalleryEntry(
    name: 'LargeMediaList',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 480,
      child: LargeMediaList(
        items: [
          LargeMediaItem(
            id: 'party',
            name: 'birthday-party.mp4',
            sizeBytes: 3 << 30,
            modified: DateTime(2024, 3, 5),
            location: 'Camera/2024',
            isVideo: true,
          ),
          LargeMediaItem(
            id: 'pano',
            name: 'mountain-panorama.tif',
            sizeBytes: 420 << 20,
            modified: DateTime(2023, 8, 14),
            location: 'Backup drive · Trips',
          ),
        ],
        selectedIds: const {'pano'},
        thumbnailBuilder: (context, item) =>
            const ColoredBox(color: Colors.blueGrey),
        onOpen: (id) => log('LargeMediaList.onOpen($id)'),
        onToggle: (id) => log('LargeMediaList.onToggle($id)'),
        onDeleteSelected: () => log('LargeMediaList.onDeleteSelected'),
        onClearSelection: () => log('LargeMediaList.onClearSelection'),
        onLoadMore: () => log('LargeMediaList.onLoadMore'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoIndexStatusPanel',
    group: 'Photos',
    build: (context, log) => PhotoIndexStatusPanel(
      total: 5000,
      hashed: 1200,
      datesRead: 1100,
      failed: 2,
      isRunning: true,
      failures: const [
        PhotoIndexFailureItem(
          id: ':photos/broken.jpg',
          name: 'broken.jpg',
          location: 'Photos',
          reason: "Can't be read as a photo",
        ),
        PhotoIndexFailureItem(
          id: 'usb:Camera/IMG_1.CR2',
          name: 'IMG_1.CR2',
          location: 'USB drive · Camera',
          reason: 'Needs a RAW converter this Quark does not have',
        ),
      ],
      showFailures: true,
      onToggleFailures: () => log('PhotoIndexStatusPanel.onToggleFailures'),
      onPause: () => log('PhotoIndexStatusPanel.onPause'),
      onResume: () => log('PhotoIndexStatusPanel.onResume'),
    ),
  ),
  GalleryEntry(
    name: 'PhoneBackupSummary',
    group: 'Photos',
    build: (context, log) => PhoneBackupSummary(
      lastBackup: '8 days ago',
      backedUp: 3398,
      remaining: 2,
      newestCapture: DateTime(2026, 11, 24),
      waitingOnICloud: 5,
      status: 'Backing up 3,398 of 3,400',
      isRunning: true,
      warning:
          "This phone hasn't backed up in 7 days. Open Quark on Wi-Fi to "
          'catch up.',
    ),
  ),
  GalleryEntry(
    name: 'PhoneBackupFailureList',
    group: 'Photos',
    build: (context, log) => PhoneBackupFailureList(
      failures: const [
        PhoneBackupFailureItem(
          id: 'asset-1',
          name: 'IMG_0042.HEIC',
          reason: "This phone couldn't open it",
        ),
        PhoneBackupFailureItem(
          id: 'asset-2',
          name: 'VID_0107.MOV',
          reason: "Your Quark didn't accept it",
        ),
      ],
      thumbnailBuilder: (context, item) =>
          ColoredBox(color: QuarkTokens.of(context).border),
      onRetry: (id) => log('PhoneBackupFailureList.onRetry($id)'),
      onRetryAll: () => log('PhoneBackupFailureList.onRetryAll'),
    ),
  ),
  GalleryEntry(
    name: 'PhoneBackupPendingBanner',
    group: 'Photos',
    build: (context, log) => PhoneBackupPendingBanner(
      message: '12 not on the Quark yet',
      onTap: () => log('PhoneBackupPendingBanner.onTap'),
    ),
  ),
  GalleryEntry(
    name: 'PhoneBackupPendingGrid',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 480,
      child: PhoneBackupPendingGrid(
        title: '4 not on the Quark yet',
        items: const [
          PhoneBackupPendingItem(id: 'asset-1', state: 'Uploading'),
          PhoneBackupPendingItem(id: 'asset-2', state: 'Waiting'),
          PhoneBackupPendingItem(id: 'asset-3', state: 'Waiting on iCloud'),
          PhoneBackupPendingItem(
            id: 'asset-4',
            state: "This phone couldn't open it",
            isFailed: true,
          ),
        ],
        thumbnailBuilder: (context, item) =>
            ColoredBox(color: QuarkTokens.of(context).border),
        emptyMessage: 'Everything on this phone is on your Quark.',
        note: 'Quark can only check the photos you allowed it to see.',
        onBackUpNow: () => log('PhoneBackupPendingGrid.onBackUpNow'),
        onRetry: (id) => log('PhoneBackupPendingGrid.onRetry($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoCategoryList',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 280,
      child: PhotoCategoryList(
        categories: _galleryCategories,
        selectedId: 'quark',
        expanded: true,
        onToggleExpanded: () => log('PhotoCategoryList.onToggleExpanded'),
        onSelected: (id) => log('PhotoCategoryList.onSelected($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoFilterBar',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 320,
      child: PhotoFilterBar(
        filters: _galleryPhotoFilters,
        onClear: (id) => log('PhotoFilterBar.onClear($id)'),
        onClearAll: () => log('PhotoFilterBar.onClearAll'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoTagChip',
    group: 'Photos',
    build: (context, log) => Wrap(
      spacing: 8,
      children: [
        PhotoTagChip(
          tag: _galleryPhotoTagsOnPhoto[0],
          onRemove: () => log('PhotoTagChip.onRemove(beach)'),
        ),
        // Another account's tag: read-only, with its owner's name.
        PhotoTagChip(
          tag: _galleryPhotoTagsOnPhoto[2],
          onRemove: () => log('PhotoTagChip.onRemove(sunset)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoTagEditor',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 360,
      child: PhotoTagEditor(
        photoCount: 3,
        tags: _galleryPhotoTagsOnPhoto,
        suggestions: _galleryPhotoTags,
        onAdd: (name) => log('PhotoTagEditor.onAdd($name)'),
        onRemove: (tag) => log('PhotoTagEditor.onRemove(${tag.id})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'FileTagFilterPicker',
    group: 'Files',
    build: (context, log) => SizedBox(
      width: 320,
      child: FileTagFilterPicker(
        tags: const [
          PhotoTagItem(id: '1', name: 'Taxes', count: 4),
          PhotoTagItem(id: '2', name: 'Receipts', count: 12),
          PhotoTagItem(id: '3', name: 'House', count: 1),
        ],
        selectedTagIds: const {'1'},
        onTagToggled: (tag, on) =>
            log('FileTagFilterPicker.onTagToggled(${tag.id}, $on)'),
        onManageTags: () => log('FileTagFilterPicker.onManageTags'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoFilterPicker',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 320,
      child: PhotoFilterPicker(
        favorites: true,
        tags: _galleryPhotoTags,
        selectedTagIds: {_galleryPhotoTags.first.id},
        onFavoritesChanged: (on) =>
            log('PhotoFilterPicker.onFavoritesChanged($on)'),
        onTagToggled: (tag, on) =>
            log('PhotoFilterPicker.onTagToggled(${tag.id}, $on)'),
        onManageTags: () => log('PhotoFilterPicker.onManageTags'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoTagList',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 320,
      child: PhotoTagList(
        tags: _galleryPhotoTags,
        onRename: (tag) => log('PhotoTagList.onRename(${tag.id})'),
        onRemove: (tag) => log('PhotoTagList.onRemove(${tag.id})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'TripList',
    group: 'Photos',
    build: (context, log) => SizedBox(
      height: 480,
      child: TripList(
        header: TripHomeCard(
          message: 'Home is near Edinburgh, United Kingdom, within 50 km.',
          onEdit: () => log('TripHomeCard.onEdit'),
        ),
        trips: const [
          TripItem(
            id: '2025-06-12',
            title: 'Lisbon, Portugal',
            subtitle: '12–19 Jun 2025 · 340 photos',
          ),
          TripItem(
            id: '2024-08-02',
            title: 'Summer in the hills',
            subtitle: '2–5 Aug 2024 · 58 photos',
            hidden: true,
          ),
        ],
        coverBuilder: (context, trip) =>
            const ColoredBox(color: Colors.blueGrey),
        onOpen: (id) => log('TripList.onOpen($id)'),
        emptyMessage: 'No trips yet.',
      ),
    ),
  ),
  GalleryEntry(
    name: 'TripHomeCard',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 360,
      child: TripHomeCard(
        message:
            'Most of your photos were taken near Edinburgh, United Kingdom. '
            'Is that home?',
        confirmLabel: 'Yes, that is home',
        onConfirm: () => log('TripHomeCard.onConfirm'),
        editLabel: 'Choose home',
        onEdit: () => log('TripHomeCard.onEdit'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'TripHomeDialog',
    group: 'Photos',
    build: (context, log) => TripHomeDialog(
      initialLat: 55.95,
      initialLon: -3.19,
      onSave: (lat, lon, radiusKm) =>
          log('TripHomeDialog.onSave($lat, $lon, $radiusKm)'),
      onCancel: () => log('TripHomeDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'PhotoCollectionLinks',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 280,
      child: PhotoCollectionLinks(
        onArchive: () => log('PhotoCollectionLinks.onArchive'),
        onPrivate: () => log('PhotoCollectionLinks.onPrivate'),
        onLocations: () => log('PhotoCollectionLinks.onLocations'),
        onTrips: () => log('PhotoCollectionLinks.onTrips'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoMediaTypeList',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 280,
      child: PhotoMediaTypeList(
        counts: const {
          PhotoMediaType.videos: 128,
          PhotoMediaType.live: 54,
          PhotoMediaType.screenshots: 311,
          PhotoMediaType.panoramas: 6,
          PhotoMediaType.selfies: 0,
          PhotoMediaType.slowMotion: 3,
        },
        selected: PhotoMediaType.screenshots,
        isPending: true,
        onSelected: (type) => log('PhotoMediaTypeList.onSelected(${type.id})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'LookBackStrip',
    group: 'Photos',
    build: (context, log) => LookBackStrip(
      years: const [
        LookBackYear(
          yearsAgo: 1,
          photos: [
            PhotoItem(id: 'beach', name: 'beach.jpg'),
            PhotoItem(id: 'cake', name: 'cake.jpg'),
          ],
        ),
        LookBackYear(
          yearsAgo: 3,
          photos: [PhotoItem(id: 'garden', name: 'garden.jpg')],
        ),
      ],
      thumbnailBuilder: (context, photo) => ColoredBox(
        color: QuarkTokens.of(context).border,
        child: Center(child: Text(photo.name)),
      ),
      onOpen: (photo) => log('LookBackStrip.onOpen(${photo.id})'),
      onDismiss: (photo) => log('LookBackStrip.onDismiss(${photo.id})'),
    ),
  ),
  GalleryEntry(
    name: 'PhotoCollectionNotice',
    group: 'Photos',
    build: (context, log) => const Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PhotoCollectionNotice(
          icon: QuarkIcons.archive_outlined,
          message:
              "Archived photos leave your library and search. They stay in "
              "albums they're already in. Nothing is deleted, and other "
              "people's views don't change.",
        ),
        PhotoCollectionNotice(
          icon: QuarkIcons.lock_outline,
          message:
              'Private photos leave your library, search, albums and '
              'slideshows until you enter your password. Nothing is deleted, '
              "and other people's views don't change.",
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoMapMissingNotice',
    group: 'Photos',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PhotoMapMissingNotice(
          onOpenSettings: () => log('PhotoMapMissingNotice.onOpenSettings'),
        ),
        const SizedBox(height: 12),
        const PhotoMapMissingNotice(),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoColumnsSlider',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 280,
      child: PhotoColumnsSlider(
        columns: 4,
        minColumns: 1,
        maxColumns: 8,
        onColumnsChanged: (c) => log('PhotoColumnsSlider.onColumnsChanged($c)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoLibrarySidebar',
    group: 'Photos',
    build: (context, log) => SizedBox(
      width: 280,
      height: 520,
      child: PhotoLibrarySidebar(
        sizeControl: PhotoColumnsSlider(
          columns: 4,
          minColumns: 1,
          maxColumns: 8,
          onColumnsChanged: (c) =>
              log('PhotoColumnsSlider.onColumnsChanged($c)'),
        ),
        categories: PhotoCategoryList(
          categories: _galleryCategories,
          selectedId: 'quark',
          expanded: false,
          onToggleExpanded: () => log('PhotoCategoryList.onToggleExpanded'),
          onSelected: (id) => log('PhotoCategoryList.onSelected($id)'),
        ),
        collections: PhotoCollectionLinks(
          onArchive: () => log('PhotoCollectionLinks.onArchive'),
          onPrivate: () => log('PhotoCollectionLinks.onPrivate'),
        ),
        mediaTypes: PhotoMediaTypeList(
          counts: const {PhotoMediaType.videos: 12, PhotoMediaType.raw: 40},
          onSelected: (type) =>
              log('PhotoMediaTypeList.onSelected(${type.id})'),
        ),
        albums: AlbumSidebarDemo(
          albums: _galleryAlbumList,
          shrinkWrap: QuarkSplitView.isCollapsed(context),
          log: log,
        ),
      ),
    ),
  ),

  GalleryEntry(
    name: 'AlbumTreeTile',
    group: 'Albums',
    build: (context, log) => AlbumTreeDemo(log: log),
  ),
  GalleryEntry(
    name: 'AlbumSidebar',
    group: 'Albums',
    build: (context, log) => SizedBox(
      width: 280,
      height: 360,
      child: AlbumSidebarDemo(
        albums: _galleryAlbumList,
        log: log,
        coverBuilder: _galleryAlbumCover,
      ),
    ),
  ),
  GalleryEntry(
    name: 'AlbumShareSheet',
    group: 'Albums',
    build: (context, log) => SizedBox(
      width: 420,
      child: AlbumShareSheet(
        shares: const [
          AlbumShareEntry(
            userId: 2,
            username: 'bob',
            role: AlbumShareRole.viewer,
          ),
          AlbumShareEntry(
            userId: 3,
            username: 'carol',
            role: AlbumShareRole.contributor,
          ),
        ],
        people: const [
          AlbumSharePerson(id: 4, username: 'dave'),
          AlbumSharePerson(id: 5, username: 'ellen'),
        ],
        onShare: (person, role) =>
            log('AlbumShareSheet.onShare(${person.username}, ${role.label})'),
        onRevoke: (entry) => log('AlbumShareSheet.onRevoke(${entry.username})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'GuestUploadSheet',
    group: 'Albums',
    build: (context, log) => SizedBox(
      width: 420,
      child: GuestUploadSheet(
        defaultFolder: "users/alice/Photos/Guest uploads/Grandma's birthday",
        links: const [
          GuestUploadLinkItem(
            id: 10,
            url: 'https://quark.local/u/demo-token-active',
            folderPath: "users/alice/Photos/Guest uploads/Grandma's birthday",
            expiryText: 'Expires in 6 days',
            isExpired: false,
            uploadedCount: 5,
            maxUploads: 200,
            contributors: [
              GuestUploadContributor(name: 'Aunt Linda', photoCount: 3),
              GuestUploadContributor(photoCount: 2),
            ],
          ),
          GuestUploadLinkItem(
            id: 11,
            url: 'https://quark.local/u/demo-token-expired',
            folderPath: "users/alice/Photos/Guest uploads/Grandma's birthday",
            expiryText: 'Expired',
            isExpired: true,
            uploadedCount: 1,
            maxUploads: 50,
            contributors: [GuestUploadContributor(name: 'Sam', photoCount: 1)],
          ),
        ],
        onCreate: (expiry, folder, limit) async => log(
          'GuestUploadSheet.onCreate(${expiry.label}, $folder, ${limit.label})',
        ),
        onCopy: (url) async => log('GuestUploadSheet.onCopy($url)'),
        onExtend: (id, expiry) =>
            log('GuestUploadSheet.onExtend($id, ${expiry.label})'),
        onRevoke: (id) => log('GuestUploadSheet.onRevoke($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'SharedAlbumBanner',
    group: 'Albums',
    build: (context, log) => const Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SharedAlbumBanner(sharedBy: 'alice'),
        SharedAlbumBanner(sharedBy: 'bob', canAddPhotos: true),
      ],
    ),
  ),
  GalleryEntry(
    name: 'AlbumCover',
    group: 'Albums',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // An album with a cover, at a sidebar row's size and a card's.
        for (final size in [24.0, 40.0])
          AlbumCover(
            album: _galleryAlbumList.last,
            size: size,
            coverBuilder: _galleryAlbumCover,
            fallback: const Icon(QuarkIcons.photo_album_outlined, size: 16),
          ),
        // No cover yet: the glyph.
        AlbumCover(
          album: const AlbumItem(id: 9, name: 'Empty'),
          size: 24,
          coverBuilder: _galleryAlbumCover,
          fallback: const Icon(QuarkIcons.photo_album_outlined, size: 16),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'AlbumPickerSheet',
    group: 'Albums',
    build: (context, log) => SizedBox(
      height: 420,
      child: QuarkSheet(
        title: 'Add 3 photos to...',
        onClose: () => log('QuarkSheet.onClose'),
        child: AlbumPickerSheet(
          albums: _galleryAlbumList,
          onPicked: (a) => log('AlbumPickerSheet.onPicked(${a.name})'),
          onRetry: () => log('AlbumPickerSheet.onRetry'),
          memberAlbumIds: const {4},
          onDone: () => log('AlbumPickerSheet.onDone'),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'SubAlbumStrip',
    group: 'Albums',
    build: (context, log) => SizedBox(
      height: 240,
      child: CustomScrollView(
        slivers: [
          SubAlbumStrip(
            albums: _galleryAlbumList.last.children,
            onSelected: (a) => log('SubAlbumStrip.onSelected(${a.name})'),
            coverBuilder: _galleryAlbumCover,
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'CollectionRulesForm',
    group: 'Albums',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        FramedViewport(
          width: 480,
          height: 760,
          child: Material(
            child: CollectionRulesFormDemo(
              initial: const CollectionRulesValue(
                matchAny: true,
                folderNames: ['Screenshots', 'Screen Shots'],
                namePatterns: ['Screenshot*', 'Screen Shot*'],
                tagIds: ['2'],
                dimensions: CollectionDimensions(
                  minWidth: 640,
                  aspect: 0.49,
                  aspectTolerance: 0.15,
                ),
              ),
              tags: const [
                PhotoTagItem(id: '1', name: 'Garden', count: 12),
                PhotoTagItem(id: '2', name: 'Receipts', count: 4),
                PhotoTagItem(id: '3', name: 'Mom', count: 31),
              ],
              log: log,
            ),
          ),
        ),
        FramedViewport(
          width: 360,
          height: 760,
          child: Material(
            child: CollectionRulesFormDemo(
              initial: CollectionRulesValue(
                from: DateTime(2024, 7, 1),
                to: DateTime(2024, 7, 31),
                folders: const [
                  CollectionFolder(
                    serial: '',
                    path: 'Trips/Rome',
                    label: 'Trips/Rome',
                    driveName: 'Internal storage',
                  ),
                ],
                favoritesOnly: true,
                reviewDays: 30,
              ),
              error: 'A collection needs at least one rule.',
              log: log,
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ReviewWindowPicker',
    group: 'Albums',
    build: (context, log) {
      int? toDo = 30;
      int? rule;
      return StatefulBuilder(
        builder: (context, setState) => SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('To-Do: how long photos stay'),
              const SizedBox(height: 8),
              ReviewWindowPicker(
                days: toDo,
                onChanged: (days) {
                  log('ReviewWindowPicker.onChanged($days)');
                  setState(() => toDo = days);
                },
              ),
              const SizedBox(height: 24),
              const Text('In a collection\'s rules, with "Not used"'),
              const SizedBox(height: 8),
              ReviewWindowPicker(
                days: rule,
                allowOff: true,
                onChanged: (days) {
                  log('ReviewWindowPicker.onChanged($days)');
                  setState(() => rule = days);
                },
              ),
            ],
          ),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'CollectionExclusionList',
    group: 'Albums',
    build: (context, log) => SizedBox(
      width: 420,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CollectionExclusionList(
            photos: const [
              CollectionExclusionItem(
                id: 'a',
                name: 'Screenshot_20240301_bank.png',
                folder: 'Pictures/Screenshots',
              ),
              CollectionExclusionItem(id: 'b', name: 'IMG_0001.PNG'),
            ],
            onRestore: (id) => log('CollectionExclusionList.onRestore($id)'),
          ),
          const SizedBox(height: 24),
          CollectionExclusionList(
            photos: const [],
            onRestore: (id) => log('CollectionExclusionList.onRestore($id)'),
          ),
          const SizedBox(height: 24),
          CollectionExclusionList(
            photos: const [],
            isLoading: true,
            onRestore: (id) => log('CollectionExclusionList.onRestore($id)'),
          ),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'AutoAddRuleForm',
    group: 'Albums',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 420,
          child: AutoAddRuleForm(
            value: AutoAddRuleValue(
              from: DateTime(2024, 7, 1),
              folders: const [
                CollectionFolder(
                  serial: '',
                  path: 'DCIM/Garden',
                  label: 'DCIM/Garden',
                  driveName: 'Internal storage',
                ),
              ],
              tags: const ['Garden'],
            ),
            onChanged: (_) => log('AutoAddRuleForm.onChanged'),
            onAddFolder: () => log('AutoAddRuleForm.onAddFolder'),
            availableTags: const ['Garden', 'Summer', 'Roses'],
          ),
        ),
        SizedBox(
          width: 360,
          child: AutoAddRuleForm(
            value: const AutoAddRuleValue(paused: true),
            error: 'Choose a date or a folder.',
            onChanged: (_) => log('AutoAddRuleForm.onChanged'),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'AutoAddLogList',
    group: 'Albums',
    build: (context, log) => SizedBox(
      width: 420,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AutoAddLogList(
            photos: [
              AutoAddLogItem(
                id: 'a',
                name: 'IMG_20240704_181502.jpg',
                folder: 'DCIM/Garden',
                addedAt: DateTime(2024, 7, 5),
              ),
              AutoAddLogItem(
                id: 'b',
                name: 'PXL_20240706.jpg',
                addedAt: DateTime(2024, 7, 6),
              ),
            ],
          ),
          const SizedBox(height: 24),
          const AutoAddLogList(photos: []),
          const SizedBox(height: 24),
          const AutoAddLogList(photos: [], isLoading: true),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'MusicCoverArt',
    group: 'Music',
    build: (context, log) => Wrap(
      spacing: 16,
      runSpacing: 16,
      children: [
        const SizedBox.square(dimension: 160, child: MusicCoverArt()),
        SizedBox.square(
          dimension: 160,
          child: MusicCoverArt(
            semanticLabel: 'Cover for Kind of Blue',
            coverBuilder: (context) => ColoredBox(
              color: QuarkTokens.of(context).primary,
              child: const Center(child: Icon(QuarkIcons.disc_full, size: 64)),
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'TrackListTile',
    group: 'Music',
    build: (context, log) => TrackListTile(
      item: const MusicTrackItem(
        path: 'Miles Davis/Kind of Blue/01 So What.flac',
        title: 'So What',
        artist: 'Miles Davis',
        album: 'Kind of Blue',
        duration: Duration(minutes: 9, seconds: 22),
      ),
      onTap: (track) => log('TrackListTile.onTap(${track.path})'),
      onPlayNext: (track) => log('TrackListTile.onPlayNext(${track.path})'),
      onAddToQueue: (track) => log('TrackListTile.onAddToQueue(${track.path})'),
      onAddToPlaylist: (track) =>
          log('TrackListTile.onAddToPlaylist(${track.path})'),
      onEditInfo: (track) => log('TrackListTile.onEditInfo(${track.path})'),
    ),
  ),
  GalleryEntry(
    name: 'MusicTagEditorDialog',
    group: 'Music',
    build: (context, log) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (ctx) => MusicTagEditorDialog(
              subtitle: '01 So What.flac',
              initial: const MusicTagValues(
                title: 'So What',
                artist: 'Miles Davis',
                albumArtist: 'Miles Davis',
                album: 'Kind of Blue',
                genre: 'Jazz',
                trackNo: 1,
                discNo: 1,
                year: 1959,
              ),
              onSave: (patch) {
                log('MusicTagEditorDialog.onSave(${patch.toJson()})');
                Navigator.of(ctx).pop();
              },
              onCancel: () {
                log('MusicTagEditorDialog.onCancel()');
                Navigator.of(ctx).pop();
              },
            ),
          ),
          child: const Text('Edit single track'),
        ),
        OutlinedButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (ctx) => MusicTagEditorDialog(
              title: 'Edit album info',
              subtitle: '5 tracks',
              initial: const MusicTagValues(
                artist: 'Miles Davis',
                albumArtist: 'Miles Davis',
                album: 'Kind of Blue',
                genre: 'Jazz',
                year: 1959,
                mixed: {MusicTagField.title, MusicTagField.trackNo},
              ),
              onSave: (patch) {
                log('MusicTagEditorDialog.onSave(${patch.toJson()})');
                Navigator.of(ctx).pop();
              },
              onCancel: () {
                log('MusicTagEditorDialog.onCancel()');
                Navigator.of(ctx).pop();
              },
            ),
          ),
          child: const Text('Edit album (mixed)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'MusicLyricsEditorDialog',
    group: 'Music',
    build: (context, log) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (ctx) => MusicLyricsEditorDialog(
              title: 'Add lyrics',
              subtitle: 'Morning on the Harbor',
              onSave: (text) {
                log('MusicLyricsEditorDialog.onSave(${text.length} chars)');
                Navigator.of(ctx).pop();
              },
              onCancel: () {
                log('MusicLyricsEditorDialog.onCancel()');
                Navigator.of(ctx).pop();
              },
            ),
          ),
          child: const Text('Add lyrics'),
        ),
        OutlinedButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (ctx) => MusicLyricsEditorDialog(
              subtitle: 'Morning on the Harbor',
              initialText:
                  '[00:00.00]Morning on the harbor\n'
                  '[00:04.00]Gulls above the tide\n'
                  '[00:08.00]Coffee on the windowsill',
              hasTiming: true,
              onSave: (text) {
                log('MusicLyricsEditorDialog.onSave(${text.length} chars)');
                Navigator.of(ctx).pop();
              },
              onRemove: () {
                log('MusicLyricsEditorDialog.onRemove()');
                Navigator.of(ctx).pop();
              },
              onCancel: () {
                log('MusicLyricsEditorDialog.onCancel()');
                Navigator.of(ctx).pop();
              },
            ),
          ),
          child: const Text('Edit timed lyrics'),
        ),
        OutlinedButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (ctx) => MusicLyricsEditorDialog(
              initialText: 'Morning on the harbor',
              isSaving: true,
              error: "Couldn't save the lyrics.",
              onSave: (_) {},
              onCancel: () => Navigator.of(ctx).pop(),
            ),
          ),
          child: const Text('Saving, with an error'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PlaylistIoExportDialog',
    group: 'Music',
    build: (context, log) => FilledButton(
      onPressed: () {
        var format = 'm3u8';
        showDialog<void>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setState) => PlaylistIoExportDialog(
              playlistName: 'Road Trip',
              selectedFormat: format,
              onFormatChanged: (next) {
                log('PlaylistIoExportDialog.onFormatChanged($next)');
                setState(() => format = next);
              },
              onExport: () {
                log('PlaylistIoExportDialog.onExport($format)');
                Navigator.of(ctx).pop();
              },
              onCancel: () {
                log('PlaylistIoExportDialog.onCancel()');
                Navigator.of(ctx).pop();
              },
            ),
          ),
        );
      },
      child: const Text('Open export dialog'),
    ),
  ),
  GalleryEntry(
    name: 'PlaylistIoResultDialog',
    group: 'Music',
    build: (context, log) => FilledButton(
      onPressed: () => showDialog<void>(
        context: context,
        builder: (ctx) => PlaylistIoResultDialog(
          summary: const PlaylistIoImportSummary(
            playlistName: 'Road Trip',
            totalCount: 16,
            matchedCount: 14,
            unmatchedCount: 2,
            matchedExact: 10,
            matchedRelocated: 3,
            matchedByTags: 1,
            missingEntries: [
              PlaylistIoMissingEntry(
                title: 'Blue in Green',
                artist: 'Bill Evans Trio',
                rawPath: 'D:\\Music\\Blue in Green.flac',
                reason: 'Not on this Quark',
              ),
              PlaylistIoMissingEntry(
                title: 'Jazz FM',
                rawPath: 'https://stream.example.com/jazz.mp3',
                reason: 'Remote stream URLs are not supported',
                remote: true,
              ),
            ],
          ),
          onOpenPlaylist: () {
            log('PlaylistIoResultDialog.onOpenPlaylist()');
            Navigator.of(ctx).pop();
          },
          onClose: () {
            log('PlaylistIoResultDialog.onClose()');
            Navigator.of(ctx).pop();
          },
        ),
      ),
      child: const Text('Open import result'),
    ),
  ),
  GalleryEntry(
    name: 'PlaylistListTile',
    group: 'Music',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PlaylistListTile(
          name: 'Road Trip',
          trackCount: 12,
          missingCount: 1,
          duration: const Duration(minutes: 42, seconds: 15),
          onTap: (name) => log('PlaylistListTile.onTap($name)'),
          onExport: (name) => log('PlaylistListTile.onExport($name)'),
          onRename: (name) => log('PlaylistListTile.onRename($name)'),
          onDelete: (name) => log('PlaylistListTile.onDelete($name)'),
        ),
        PlaylistListTile(
          name: 'Played in the last month',
          trackCount: 0,
          isSmart: true,
          ruleSummary: 'Played in the last 30 days',
          onTap: (name) => log('PlaylistListTile.onTap($name)'),
          onEditRules: (name) => log('PlaylistListTile.onEditRules($name)'),
          onExport: (name) => log('PlaylistListTile.onExport($name)'),
          onRename: (name) => log('PlaylistListTile.onRename($name)'),
          onDelete: (name) => log('PlaylistListTile.onDelete($name)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'SmartPlaylistRuleRow',
    group: 'Music',
    build: (context, log) {
      var rule = const SmartPlaylistRuleDraft(
        field: SmartPlaylistField.lastPlayed,
        op: SmartPlaylistOperator.inLastDays,
        value: '30',
      );
      return StatefulBuilder(
        builder: (ctx, setState) => SmartPlaylistRuleRow(
          index: 0,
          rule: rule,
          onChanged: (next) {
            log('SmartPlaylistRuleRow.onChanged(${next.plainClause})');
            setState(() => rule = next);
          },
          onRemove: () => log('SmartPlaylistRuleRow.onRemove()'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'SmartPlaylistEditor',
    group: 'Music',
    build: (context, log) => FilledButton(
      onPressed: () {
        var draft = defaultSmartPlaylistPresets.first.draft;
        showDialog<void>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setState) => SmartPlaylistEditor(
              draft: draft,
              previewCount: 42,
              onDraftChanged: (next) {
                log('SmartPlaylistEditor.onDraftChanged(${next.plainSummary})');
                setState(() => draft = next);
              },
              onSave: () {
                log('SmartPlaylistEditor.onSave(${draft.name})');
                Navigator.of(ctx).pop();
              },
              onCancel: () {
                log('SmartPlaylistEditor.onCancel()');
                Navigator.of(ctx).pop();
              },
            ),
          ),
        );
      },
      child: const Text('Open smart playlist editor'),
    ),
  ),
  GalleryEntry(
    name: 'SmartPlaylistHeader',
    group: 'Music',
    build: (context, log) => SmartPlaylistHeader(
      ruleSummary: 'Matches all rules: Genre is Jazz · Rated 4+ stars',
      totalCount: 28,
      onPlay: () => log('SmartPlaylistHeader.onPlay()'),
      onEditRules: () => log('SmartPlaylistHeader.onEditRules()'),
      onSaveSnapshot: () => log('SmartPlaylistHeader.onSaveSnapshot()'),
      onExport: () => log('SmartPlaylistHeader.onExport()'),
      onRename: () => log('SmartPlaylistHeader.onRename()'),
      onDelete: () => log('SmartPlaylistHeader.onDelete()'),
    ),
  ),
  GalleryEntry(
    name: 'PlaylistTrackTile',
    group: 'Music',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PlaylistTrackTile(
          item: const MusicTrackItem(
            path: 'Miles Davis/Kind of Blue/01 So What.flac',
            title: 'So What',
            artist: 'Miles Davis',
            album: 'Kind of Blue',
            duration: Duration(minutes: 9, seconds: 22),
          ),
          index: 0,
          reorderable: false,
          onTap: (track) => log('PlaylistTrackTile.onTap(${track.path})'),
          onRemove: () => log('PlaylistTrackTile.onRemove(0)'),
        ),
        PlaylistTrackTile(
          item: const MusicTrackItem(
            path: 'deleted/old.flac',
            title: 'Removed Song',
            duration: Duration(minutes: 3, seconds: 10),
          ),
          index: 1,
          missing: true,
          reorderable: false,
          onRemove: () => log('PlaylistTrackTile.onRemove(1)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'MusicHistoryRow',
    group: 'Music',
    build: (context, log) => MusicHistoryRow(
      title: 'Most played',
      icon: QuarkIcons.play_arrow,
      keyPrefix: 'music_most',
      showPlayCount: true,
      items: const [
        MusicHistoryItem(
          track: MusicTrackItem(
            path: 'Miles Davis/Kind of Blue/01 So What.flac',
            title: 'So What',
            artist: 'Miles Davis',
            album: 'Kind of Blue',
          ),
          playCount: 7,
        ),
        MusicHistoryItem(
          track: MusicTrackItem(
            path: 'Nina Simone/I Put a Spell on You/06 Feeling Good.flac',
            serial: 'USB1',
            title: 'Feeling Good',
            artist: 'Nina Simone',
            album: 'I Put a Spell on You',
          ),
          playCount: 1,
        ),
      ],
      onTap: (item) => log('MusicHistoryRow.onTap(${item.id})'),
    ),
  ),
  GalleryEntry(
    name: 'LyricsLookupPanel',
    group: 'Music',
    build: (context, log) {
      const details = LyricsLookupDetails(
        title: 'Morning on the Harbor',
        artist: 'The Tide Pools',
        album: 'Salt Air',
        length: Duration(minutes: 3, seconds: 41),
      );
      const found = [
        MusicLyricLine(text: 'Morning on the harbor'),
        MusicLyricLine(text: 'Gulls above the tide'),
        MusicLyricLine(text: ''),
        MusicLyricLine(text: 'Coffee on the windowsill'),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final stage in LyricsLookupStage.values) ...[
            Text(stage.name),
            const SizedBox(height: 8),
            LyricsLookupPanel(
              height: stage == LyricsLookupStage.confirm ? 460 : 300,
              stage: stage,
              details: details,
              service: 'LRCLIB',
              host: 'lrclib.net',
              lines: found,
              onStart: () => log('LyricsLookupPanel.onStart'),
              onSearch: (sent) => log(
                'LyricsLookupPanel.onSearch(${sent.title}, ${sent.artist}, '
                '${sent.album}, ${sent.lengthLabel})',
              ),
              onSave: () => log('LyricsLookupPanel.onSave'),
              onCancel: () => log('LyricsLookupPanel.onCancel'),
              onAdd: () => log('LyricsLookupPanel.onAdd'),
            ),
            const SizedBox(height: 24),
          ],
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'MusicLyricsView',
    group: 'Music',
    build: (context, log) {
      const sampleLines = [
        MusicLyricLine(
          time: Duration(seconds: 0),
          text: 'Morning on the harbor',
        ),
        MusicLyricLine(
          time: Duration(seconds: 4),
          text: 'Gulls above the tide',
        ),
        MusicLyricLine(
          time: Duration(seconds: 8),
          text: 'Coffee on the windowsill',
        ),
        MusicLyricLine(
          time: Duration(seconds: 12),
          text: 'Gulls above the tide',
        ),
        MusicLyricLine(time: Duration(seconds: 16), text: ''),
        MusicLyricLine(
          time: Duration(seconds: 20),
          text: 'Lanterns down the quay',
        ),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MusicLyricsView(
            height: 280,
            synced: true,
            position: const Duration(seconds: 9),
            lines: sampleLines,
            onSeek: (time) => log('MusicLyricsView.onSeek(${time.inSeconds}s)'),
          ),
          const SizedBox(height: 24),
          // Side by side, so the entry stays one screen tall.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    const Text('Reduced motion: jumps to the current line'),
                    MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(disableAnimations: true),
                      child: MusicLyricsView(
                        height: 200,
                        synced: true,
                        position: const Duration(seconds: 9),
                        lines: sampleLines,
                        onSeek: (time) => log(
                          'MusicLyricsView(reducedMotion).onSeek('
                          '${time.inSeconds}s)',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    const Text('Plain lyrics, with an edit button'),
                    MusicLyricsView(
                      height: 200,
                      lines: const [
                        MusicLyricLine(text: 'Morning on the harbor'),
                        MusicLyricLine(text: 'Gulls above the tide'),
                      ],
                      onEdit: () => log('MusicLyricsView.onEdit'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    const Text('No lyrics, with Add lyrics'),
                    MusicLyricsView(
                      height: 200,
                      lines: const [],
                      onAdd: () => log('MusicLyricsView.onAdd'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'MusicCompactPlaybackBar',
    group: 'Music',
    build: (context, log) => MusicCompactPlaybackBar(
      position: const Duration(minutes: 1, seconds: 12),
      duration: const Duration(minutes: 3, seconds: 45),
      isPlaying: true,
      onTogglePlay: () => log('MusicCompactPlaybackBar.onTogglePlay'),
      onSeek: (time) =>
          log('MusicCompactPlaybackBar.onSeek(${time.inSeconds}s)'),
      onPrevious: () => log('MusicCompactPlaybackBar.onPrevious'),
      onNext: () => log('MusicCompactPlaybackBar.onNext'),
    ),
  ),
  GalleryEntry(
    name: 'MusicPlayerLyricsLayout',
    group: 'Music',
    build: (context, log) => SizedBox(
      height: 360,
      child: MusicPlayerLyricsLayout(
        showLyrics: true,
        controls: Padding(
          padding: const EdgeInsets.all(24),
          child: MusicQueueControls(
            shuffle: false,
            repeat: MusicRepeatMode.off,
            onShuffle: () => log('MusicPlayerLyricsLayout.onShuffle'),
            onPrevious: () => log('MusicPlayerLyricsLayout.onPrevious'),
            onNext: () => log('MusicPlayerLyricsLayout.onNext'),
            onRepeat: () => log('MusicPlayerLyricsLayout.onRepeat'),
          ),
        ),
        lyrics: MusicLyricsView(
          synced: true,
          position: const Duration(seconds: 8),
          lines: const [
            MusicLyricLine(
              time: Duration(seconds: 0),
              text: 'Morning on the harbor',
            ),
            MusicLyricLine(
              time: Duration(seconds: 4),
              text: 'Gulls above the tide',
            ),
            MusicLyricLine(
              time: Duration(seconds: 8),
              text: 'Coffee on the windowsill',
            ),
            MusicLyricLine(
              time: Duration(seconds: 12),
              text: 'Lanterns down the quay',
            ),
          ],
          onSeek: (time) =>
              log('MusicPlayerLyricsLayout.onSeek(${time.inSeconds}s)'),
        ),
        compactControls: MusicCompactPlaybackBar(
          position: const Duration(seconds: 8),
          duration: const Duration(minutes: 3),
          isPlaying: true,
          onTogglePlay: () => log('MusicPlayerLyricsLayout.onTogglePlay'),
          onSeek: (time) =>
              log('MusicPlayerLyricsLayout.onSeek(${time.inSeconds}s)'),
          onPrevious: () => log('MusicPlayerLyricsLayout.onPrevious'),
          onNext: () => log('MusicPlayerLyricsLayout.onNext'),
        ),
      ),
    ),
  ),
  GalleryEntry(
    name: 'MusicQueueControls',
    group: 'Music',
    build: (context, log) => MusicQueueControls(
      shuffle: true,
      repeat: MusicRepeatMode.one,
      onShuffle: () => log('MusicQueueControls.onShuffle'),
      onPrevious: () => log('MusicQueueControls.onPrevious'),
      onNext: () => log('MusicQueueControls.onNext'),
      onRepeat: () => log('MusicQueueControls.onRepeat'),
    ),
  ),
  GalleryEntry(
    name: 'MusicVolumeControl',
    group: 'Music',
    build: (context, log) => MusicVolumeControl(
      volume: 0.6,
      muted: false,
      onToggleMute: () => log('MusicVolumeControl.onToggleMute'),
      onVolumeChanged: (level) =>
          log('MusicVolumeControl.onVolumeChanged($level)'),
    ),
  ),
  GalleryEntry(
    name: 'MusicAudiobookControls',
    group: 'Music',
    build: (context, log) => MusicAudiobookControls(
      onSkipBack: () => log('MusicAudiobookControls.onSkipBack'),
      onSkipForward: () => log('MusicAudiobookControls.onSkipForward'),
      sleepRemaining: const Duration(minutes: 12, seconds: 5),
      onSleepAfter: (after) =>
          log('MusicAudiobookControls.onSleepAfter($after)'),
      onSleepAtChapterEnd: () =>
          log('MusicAudiobookControls.onSleepAtChapterEnd'),
      onSleepOff: () => log('MusicAudiobookControls.onSleepOff'),
      onAddBookmark: () => log('MusicAudiobookControls.onAddBookmark'),
      onOpenBookmarks: () => log('MusicAudiobookControls.onOpenBookmarks'),
    ),
  ),
  GalleryEntry(
    name: 'MusicBookmarkList',
    group: 'Music',
    build: (context, log) => MusicBookmarkList(
      bookmarks: const [
        MusicBookmarkItem(
          id: 1,
          position: Duration(minutes: 14, seconds: 2),
          note: 'Where the map turns up',
        ),
        MusicBookmarkItem(id: 2, position: Duration(hours: 2, minutes: 7)),
      ],
      onSelected: (b) => log('MusicBookmarkList.onSelected(${b.id})'),
      onDelete: (b) => log('MusicBookmarkList.onDelete(${b.id})'),
    ),
  ),
  GalleryEntry(
    name: 'MusicChapterBar',
    group: 'Music',
    build: (context, log) => MusicChapterBar(
      chapters: const [
        ChapterItem(start: Duration.zero, title: 'Opening Credits'),
        ChapterItem(start: Duration(minutes: 4), title: 'The Long Road North'),
        ChapterItem(start: Duration(minutes: 31)),
      ],
      position: const Duration(minutes: 12, seconds: 40),
      onSeek: (to) => log('MusicChapterBar.onSeek($to)'),
      onOpenList: () => log('MusicChapterBar.onOpenList'),
    ),
  ),
  GalleryEntry(
    name: 'MusicWaveformScrubber',
    group: 'Music',
    // Tap, drag or use the arrow keys; each seek goes to the event panel.
    build: (context, log) => Padding(
      padding: const EdgeInsets.all(16),
      child: MusicWaveformScrubber(
        peaks: [
          for (var i = 0; i < 300; i++)
            ((i * 37) % 100) / 100 * (i % 60 < 45 ? 1 : 0.15),
        ],
        position: const Duration(seconds: 42),
        duration: const Duration(minutes: 2, seconds: 10),
        onSeek: (to) => log('MusicWaveformScrubber.onSeek($to)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'MusicMiniPlayer',
    group: 'Music',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MusicMiniPlayer(
          title: 'So What',
          subtitle: 'Miles Davis',
          isPlaying: true,
          progress: 0.4,
          onPlayPause: () => log('MusicMiniPlayer.onPlayPause'),
          onNext: () => log('MusicMiniPlayer.onNext'),
          onOpen: () => log('MusicMiniPlayer.onOpen'),
          onClose: () => log('MusicMiniPlayer.onClose'),
        ),
        const SizedBox(height: 16),
        // Loading under reduced motion: the loader pulses rather than spins.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: MusicMiniPlayer(
            title: 'Freddie Freeloader',
            subtitle: 'Miles Davis',
            isPlaying: false,
            isLoading: true,
            onPlayPause: () => log('MusicMiniPlayer.onPlayPause'),
            onOpen: () => log('MusicMiniPlayer.onOpen'),
          ),
        ),
        const SizedBox(height: 16),
        // A chat voice message, after one that would not play.
        MusicMiniPlayer(
          title: 'ada',
          subtitle: 'Voice message',
          error: 'Skipped a message',
          isPlaying: true,
          progress: 0.6,
          coverBuilder: (_) => const Icon(QuarkIcons.mic),
          coverLabel: 'Voice message',
          openLabel: 'Go to message',
          speed: 1.5,
          onSpeed: () => log('MusicMiniPlayer.onSpeed'),
          onPlayPause: () => log('MusicMiniPlayer.onPlayPause'),
          onNext: () => log('MusicMiniPlayer.onNext'),
          onOpen: () => log('MusicMiniPlayer.onOpen'),
          onClose: () => log('MusicMiniPlayer.onClose'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'MusicQueueList',
    group: 'Music',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MusicQueueList(
          sourceTitle: 'Kind of Blue',
          shuffleMode: MusicQueueShuffleMode.trueShuffle,
          canUndo: true,
          showHistory: true,
          history: const [
            MusicTrackItem(
              path: 'Miles Davis/Kind of Blue/00 Flamenco Sketches.flac',
              title: 'Flamenco Sketches',
              artist: 'Miles Davis',
              album: 'Kind of Blue',
              duration: Duration(minutes: 9, seconds: 26),
            ),
          ],
          nowPlaying: const MusicTrackItem(
            path: 'Miles Davis/Kind of Blue/01 So What.flac',
            title: 'So What',
            artist: 'Miles Davis',
            album: 'Kind of Blue',
            duration: Duration(minutes: 9, seconds: 22),
          ),
          queued: const [
            MusicTrackItem(
              path: 'Nina Simone/I Put a Spell on You/06 Feeling Good.flac',
              title: 'Feeling Good',
              artist: 'Nina Simone',
              album: 'I Put a Spell on You',
              duration: Duration(minutes: 2, seconds: 53),
            ),
          ],
          upcoming: const [
            MusicTrackItem(
              path: 'Miles Davis/Kind of Blue/02 Freddie Freeloader.flac',
              title: 'Freddie Freeloader',
              artist: 'Miles Davis',
              album: 'Kind of Blue',
              duration: Duration(minutes: 9, seconds: 46),
            ),
            MusicTrackItem(
              path: 'Miles Davis/Kind of Blue/03 Blue in Green.flac',
              title: 'Blue in Green',
              artist: 'Miles Davis',
              album: 'Kind of Blue',
              duration: Duration(minutes: 5, seconds: 37),
            ),
          ],
          onToggleHistory: () => log('MusicQueueList.onToggleHistory'),
          onTapHistory: (i) => log('MusicQueueList.onTapHistory($i)'),
          onTapQueued: (i) => log('MusicQueueList.onTapQueued($i)'),
          onReorderQueued: (from, to) =>
              log('MusicQueueList.onReorderQueued($from -> $to)'),
          onRemoveQueued: (i) => log('MusicQueueList.onRemoveQueued($i)'),
          onClearQueue: () => log('MusicQueueList.onClearQueue'),
          onTapUpcoming: (i) => log('MusicQueueList.onTapUpcoming($i)'),
          onPromoteUpcoming: (i) => log('MusicQueueList.onPromoteUpcoming($i)'),
          onRemoveUpcoming: (i) => log('MusicQueueList.onRemoveUpcoming($i)'),
          onShuffleModeChanged: (mode) =>
              log('MusicQueueList.onShuffleModeChanged(${mode.name})'),
          onReshuffle: () => log('MusicQueueList.onReshuffle'),
          onUndo: () => log('MusicQueueList.onUndo'),
          onSaveAsPlaylist: () => log('MusicQueueList.onSaveAsPlaylist'),
        ),
        const SizedBox(height: 16),
        // Reduced motion variant: Played earlier toggles instantly and saving
        // shows a pulsing loader instead of spinning.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: MusicQueueList(
            sourceTitle: 'Kind of Blue',
            shuffleMode: MusicQueueShuffleMode.off,
            savingPlaylist: true,
            showHistory: false,
            history: const [
              MusicTrackItem(
                path: 'Miles Davis/Kind of Blue/00 Flamenco Sketches.flac',
                title: 'Flamenco Sketches',
                artist: 'Miles Davis',
                album: 'Kind of Blue',
              ),
            ],
            nowPlaying: const MusicTrackItem(
              path: 'Miles Davis/Kind of Blue/01 So What.flac',
              title: 'So What',
              artist: 'Miles Davis',
              album: 'Kind of Blue',
            ),
            onToggleHistory: () =>
                log('MusicQueueList(reducedMotion).onToggleHistory'),
            onSaveAsPlaylist: () =>
                log('MusicQueueList(reducedMotion).onSaveAsPlaylist'),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookCover',
    group: 'Books',
    build: (context, log) => const Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 16,
      children: [
        SizedBox(
          width: 140,
          child: QuarkBookCover(
            title: 'Pride and Prejudice',
            author: 'Jane Austen',
            progress: 0.4,
          ),
        ),
        SizedBox(
          width: 140,
          child: QuarkBookCover(
            title: 'The Old Farmhouse Cookbook',
            author: 'Margaret Ellis',
            finished: true,
          ),
        ),
        SizedBox(
          width: 140,
          child: QuarkBookCover(title: 'Tax guide 2026', isPdf: true),
        ),
        SizedBox(
          width: 44,
          child: QuarkBookCover(title: 'Small cover', progress: 0.7),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookGrid',
    group: 'Books',
    build: (context, log) => SizedBox(
      height: 520,
      child: QuarkBookGrid(
        books: _galleryBooks,
        onOpen: (book) => log('QuarkBookGrid.onOpen(${book.id})'),
        onMarkFinished: (book) =>
            log('QuarkBookGrid.onMarkFinished(${book.id})'),
        onMarkUnread: (book) => log('QuarkBookGrid.onMarkUnread(${book.id})'),
        onAddToCollection: (book) =>
            log('QuarkBookGrid.onAddToCollection(${book.id})'),
        onSelect: (book) => log('QuarkBookGrid.onSelect(${book.id})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookFilterBar',
    group: 'Books',
    build: (context, log) {
      var status = BookStatusFilter.all;
      var kind = BookKindFilter.all;
      String? drive;
      return StatefulBuilder(
        builder: (context, setState) => QuarkBookFilterBar(
          status: status,
          kind: kind,
          drives: const [
            BookDrive(id: 'internal', name: 'Built-in storage'),
            BookDrive(id: 'SN1', name: 'Photos drive'),
          ],
          drive: drive,
          onStatus: (s) {
            log('QuarkBookFilterBar.onStatus(${s.name})');
            setState(() => status = s);
          },
          onKind: (k) {
            log('QuarkBookFilterBar.onKind(${k.name})');
            setState(() => kind = k);
          },
          onDrive: (d) {
            log('QuarkBookFilterBar.onDrive($d)');
            setState(() => drive = d);
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookShelfRow',
    group: 'Books',
    build: (context, log) {
      Widget shelf() => QuarkBookShelfRow(
        books: [
          for (final book in _galleryBooks)
            if (!book.finished) book,
          for (var i = 1; i <= 5; i++)
            BookItem(
              id: 'more/book$i.epub',
              title: 'Another book $i',
              author: 'Some Author',
              progress: i / 10,
            ),
        ],
        onOpen: (book) => log('QuarkBookShelfRow.onOpen(${book.id})'),
        onMarkFinished: (book) =>
            log('QuarkBookShelfRow.onMarkFinished(${book.id})'),
        onMarkUnread: (book) =>
            log('QuarkBookShelfRow.onMarkUnread(${book.id})'),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          shelf(),
          const SizedBox(height: 24),
          const Text('Reduced motion: the arrows jump instead of gliding'),
          const SizedBox(height: 8),
          MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: shelf(),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBookAuthorRow',
    group: 'Books',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final author in _galleryAuthors)
          QuarkBookAuthorRow(
            author: author,
            onOpen: (a) => log('QuarkBookAuthorRow.onOpen(${a.id})'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookSeriesCard',
    group: 'Books',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final series in _gallerySeries)
          QuarkBookSeriesCard(
            series: series,
            onOpen: (s) => log('QuarkBookSeriesCard.onOpen(${s.id})'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookNextUp',
    group: 'Books',
    build: (context, log) => QuarkBookNextUp(
      next: const BookItem(
        id: 'tolkien/two-towers.epub',
        title: 'The Two Towers',
        author: 'J. R. R. Tolkien',
      ),
      series: 'The Lord of the Rings',
      onOpen: (b) => log('QuarkBookNextUp.onOpen(${b.id})'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookEndPanel',
    group: 'Books',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        QuarkBookEndPanel(
          finished: false,
          onMarkFinished: () =>
              log('QuarkBookEndPanel(unfinished).onMarkFinished'),
          onBackToBooks: () =>
              log('QuarkBookEndPanel(unfinished).onBackToBooks'),
        ),
        QuarkBookEndPanel(
          finished: true,
          onBackToBooks: () => log('QuarkBookEndPanel(finished).onBackToBooks'),
        ),
        QuarkBookEndPanel(
          finished: false,
          onMarkFinished: () =>
              log('QuarkBookEndPanel(withNext).onMarkFinished'),
          onBackToBooks: () => log('QuarkBookEndPanel(withNext).onBackToBooks'),
          nextUp: QuarkBookNextUp(
            next: const BookItem(
              id: 'tolkien/two-towers.epub',
              title: 'The Two Towers',
              author: 'J. R. R. Tolkien',
            ),
            series: 'The Lord of the Rings',
            showHeading: false,
            onOpen: (b) => log('QuarkBookEndPanel.nextUp.onOpen(${b.id})'),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookListRow',
    group: 'Books',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final book in _galleryBooks)
          QuarkBookListRow(
            book: book,
            onOpen: (book) => log('QuarkBookListRow.onOpen(${book.id})'),
            onMarkFinished: (book) =>
                log('QuarkBookListRow.onMarkFinished(${book.id})'),
            onMarkUnread: (book) =>
                log('QuarkBookListRow.onMarkUnread(${book.id})'),
            onAbout: (book) => log('QuarkBookListRow.onAbout(${book.id})'),
            onAddToCollection: (book) =>
                log('QuarkBookListRow.onAddToCollection(${book.id})'),
            onSelect: (book) => log('QuarkBookListRow.onSelect(${book.id})'),
          ),
        const SizedBox(height: 24),
        const Text('Selecting: the first book is selected'),
        for (final book in _galleryBooks)
          QuarkBookListRow(
            book: book,
            selected: book == _galleryBooks.first,
            onOpen: (book) => log('QuarkBookListRow.onOpen(${book.id})'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookDetails',
    group: 'Books',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        QuarkBookDetails(
          book: BookDetailsItem(
            id: 'earthsea/tombs.epub',
            title: 'The Tombs of Atuan',
            authors: const ['Ursula K. Le Guin'],
            series: 'Earthsea',
            seriesNumber: 2,
            description:
                'A young girl is taken from her family to serve the '
                'nameless powers of an ancient tomb.\n\n'
                'Years later a wizard comes looking for what is hidden '
                'there, and she must decide whom to trust.\n\n'
                '${'It is a quiet, strange and lovely book. ' * 8}',
            publisher: 'Atheneum',
            published: '1971',
            language: 'English',
            size: 1536 * 1024,
            drive: 'Built-in storage',
            folder: 'Books/Earthsea',
            progress: 0.45,
            startedAt: DateTime(2026, 12, 1),
          ),
          onRead: () => log('QuarkBookDetails.onRead'),
          onToggleDescription: () =>
              log('QuarkBookDetails.onToggleDescription'),
          onMarkFinished: () => log('QuarkBookDetails.onMarkFinished'),
          onMarkUnread: () => log('QuarkBookDetails.onMarkUnread'),
          onAddToCollection: () => log('QuarkBookDetails.onAddToCollection'),
          onDownload: () => log('QuarkBookDetails.onDownload'),
          onEdit: () => log('QuarkBookDetails.onEdit'),
          onShowInFiles: () => log('QuarkBookDetails.onShowInFiles'),
          onAuthor: (author) => log('QuarkBookDetails.onAuthor($author)'),
          onSeries: () => log('QuarkBookDetails.onSeries'),
        ),
        const Divider(height: 48),
        QuarkBookDetails(
          book: const BookDetailsItem(
            id: 'notes.pdf',
            title: 'Meeting notes',
            isPdf: true,
          ),
          loading: true,
          onRead: () => log('QuarkBookDetails.onRead'),
          onDownload: () => log('QuarkBookDetails.onDownload'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookEditDialog',
    group: 'Books',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        QuarkBookEditDialog(
          value: const BookEditValue(
            title: 'The Tombs of Atuan',
            authors: ['Ursula K. Le Guin'],
            series: 'Earthsea',
            seriesNumber: 2,
          ),
          own: const BookEditValue(title: 'Unknown', authors: ['Le Guin, U.']),
          knownAuthors: const ['Ursula K. Le Guin', 'Ursula Vernon'],
          knownSeries: const ['Earthsea', 'Hainish Cycle'],
          onChangeCover: () => log('QuarkBookEditDialog.onChangeCover'),
          onUseOwnCover: () => log('QuarkBookEditDialog.onUseOwnCover'),
          onSave: (value) => log('QuarkBookEditDialog.onSave(${value.title})'),
          onUseOwn: () => log('QuarkBookEditDialog.onUseOwn'),
          onCancel: () => log('QuarkBookEditDialog.onCancel'),
        ),
        QuarkBookEditDialog(
          value: null,
          own: const BookEditValue(),
          error: "Couldn't load the book's details.",
          onSave: (_) {},
          onUseOwn: () {},
          onCancel: () => log('QuarkBookEditDialog.onCancel'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookCollectionCard',
    group: 'Books',
    build: (context, log) => Wrap(
      spacing: 16,
      runSpacing: 16,
      children: [
        for (final collection in _galleryCollections)
          SizedBox(
            width: 160,
            child: QuarkBookCollectionCard(
              collection: collection,
              onOpen: (c) => log('QuarkBookCollectionCard.onOpen(${c.id})'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookCollectionGrid',
    group: 'Books',
    build: (context, log) => SizedBox(
      height: 520,
      child: QuarkBookCollectionGrid(
        collections: _galleryCollections,
        onOpen: (c) => log('QuarkBookCollectionGrid.onOpen(${c.id})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkBookCollectionSheet',
    group: 'Books',
    build: (context, log) {
      final checked = <String>{'1'};
      return StatefulBuilder(
        builder: (context, setState) => QuarkBookCollectionSheet(
          collections: _galleryCollections,
          checkedIds: checked,
          busyIds: const {'3'},
          onToggle: (collection, isChecked) {
            log(
              'QuarkBookCollectionSheet.onToggle(${collection.id}, $isChecked)',
            );
            setState(
              () => isChecked
                  ? checked.add(collection.id)
                  : checked.remove(collection.id),
            );
          },
          onNewCollection: () =>
              log('QuarkBookCollectionSheet.onNewCollection()'),
          onDone: () => log('QuarkBookCollectionSheet.onDone()'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'BookOfflineBadge',
    group: 'Books',
    build: (context, log) => Wrap(
      spacing: 12,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        BookOfflineBadge(
          state: const BookOfflineItemState(
            status: BookOfflineStatus.saved,
            bytes: 14800000,
          ),
          showSize: true,
          onTap: () => log('BookOfflineBadge.onTap(saved)'),
        ),
        const BookOfflineBadge(
          state: BookOfflineItemState(
            status: BookOfflineStatus.downloading,
            progress: 0.45,
          ),
        ),
        const BookOfflineBadge(
          state: BookOfflineItemState(status: BookOfflineStatus.failed),
        ),
        const BookOfflineBadge(
          state: BookOfflineItemState(status: BookOfflineStatus.saved),
          compact: true,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'BookOfflineBanner',
    group: 'Books',
    build: (context, log) => BookOfflineBanner(
      headline: 'Offline — showing books saved on this phone',
      detail: '2 reading positions will sync when you reconnect.',
      onRetry: () => log('BookOfflineBanner.onRetry()'),
    ),
  ),
  GalleryEntry(
    name: 'BookOfflineStorageBar',
    group: 'Books',
    build: (context, log) => BookOfflineStorageBar(
      bookCount: 3,
      usedBytes: 44564480,
      limitBytes: 2 * 1024 * 1024 * 1024,
      summary: '3 books · 42.5 MB of 2 GB used on this phone',
      onRemoveAll: () => log('BookOfflineStorageBar.onRemoveAll()'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkReadingGoalRing',
    group: 'Books',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 16,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const QuarkReadingGoalRing(completedMinutes: 0, goalMinutes: 30),
        const QuarkReadingGoalRing(completedMinutes: 18, goalMinutes: 30),
        const QuarkReadingGoalRing(completedMinutes: 30, goalMinutes: 30),
        // The reduced-motion variant: snaps directly to its fill without sweeping.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: const QuarkReadingGoalRing(
            completedMinutes: 20,
            goalMinutes: 30,
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkReadingWeekBars',
    group: 'Books',
    build: (context, log) => const QuarkReadingWeekBars(
      days: [
        ReadingDayItem(key: '2026-12-10', label: 'Thu', minutes: 25),
        ReadingDayItem(key: '2026-12-11', label: 'Fri', minutes: 45),
        ReadingDayItem(key: '2026-12-12', label: 'Sat', minutes: 0),
        ReadingDayItem(key: '2026-12-13', label: 'Sun', minutes: 60),
        ReadingDayItem(key: '2026-12-14', label: 'Mon', minutes: 15),
        ReadingDayItem(key: '2026-12-15', label: 'Tue', minutes: 30),
        ReadingDayItem(
          key: '2026-12-16',
          label: 'Wed',
          minutes: 40,
          isToday: true,
        ),
      ],
      totalLabel: '3h 35m',
    ),
  ),
  GalleryEntry(
    name: 'QuarkReadingStreakTile',
    group: 'Books',
    build: (context, log) =>
        const QuarkReadingStreakTile(currentDays: 4, longestDays: 14),
  ),
  GalleryEntry(
    name: 'QuarkFinishedBooksRow',
    group: 'Books',
    build: (context, log) => QuarkFinishedBooksRow(
      books: const [
        BookItem(
          id: 'dune.epub',
          title: 'Dune',
          author: 'Frank Herbert',
          finished: true,
        ),
        BookItem(
          id: 'earthsea.epub',
          title: 'A Wizard of Earthsea',
          author: 'Ursula K. Le Guin',
          finished: true,
        ),
        BookItem(
          id: 'manual.pdf',
          title: 'Field Guide',
          isPdf: true,
          finished: true,
        ),
      ],
      onOpen: (book) => log('QuarkFinishedBooksRow.onOpen(${book.id})'),
    ),
  ),
  GalleryEntry(
    name: 'AlbumGridTile',
    group: 'Music',
    build: (context, log) => SizedBox(
      width: 220,
      child: AlbumGridTile(
        albumKey: 'kind-of-blue',
        title: 'Kind of Blue',
        albumArtist: 'Miles Davis',
        year: 1959,
        trackCount: 5,
        onTap: (key) => log('AlbumGridTile.onTap($key)'),
        onAddToPlaylist: (key) => log('AlbumGridTile.onAddToPlaylist($key)'),
        onEditInfo: (key) => log('AlbumGridTile.onEditInfo($key)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'ArtistListTile',
    group: 'Music',
    build: (context, log) => ArtistListTile(
      name: 'Nina Simone',
      albumCount: 8,
      trackCount: 74,
      onTap: (name) => log('ArtistListTile.onTap($name)'),
    ),
  ),
  GalleryEntry(
    name: 'ClassicalBreadcrumb',
    group: 'Music',
    build: (context, log) => ClassicalBreadcrumb(
      segments: const [
        'Composers',
        'Ludwig van Beethoven',
        'Symphony No. 5 in C minor, Op. 67',
      ],
      onSelect: (index) => log('ClassicalBreadcrumb.onSelect($index)'),
    ),
  ),
  GalleryEntry(
    name: 'ClassicalComposerTile',
    group: 'Music',
    build: (context, log) => ClassicalComposerTile(
      item: const ClassicalComposerItem(
        name: 'Ludwig van Beethoven',
        sortName: 'Beethoven, Ludwig van',
        workCount: 9,
        recordingCount: 14,
        trackCount: 36,
      ),
      onTap: (name) => log('ClassicalComposerTile.onTap($name)'),
    ),
  ),
  GalleryEntry(
    name: 'ClassicalWorkTile',
    group: 'Music',
    build: (context, log) => ClassicalWorkTile(
      item: const ClassicalWorkItem(
        workKey: 'mb:sym5',
        title: 'Symphony No. 5 in C minor, Op. 67',
        composer: 'Ludwig van Beethoven',
        catalogNo: 'Op. 67',
        recordingCount: 3,
        trackCount: 12,
      ),
      onTap: (workKey) => log('ClassicalWorkTile.onTap($workKey)'),
    ),
  ),
  GalleryEntry(
    name: 'ClassicalRecordingCard',
    group: 'Music',
    build: (context, log) => ClassicalRecordingCard(
      recording: const ClassicalRecordingItem(
        recordingKey: 'rec-karajan-1963',
        albumKey: 'alb-sym5',
        albumTitle: 'Beethoven: Symphonies 5 & 7',
        year: 1963,
        conductor: 'Herbert von Karajan',
        ensemble: 'Berliner Philharmoniker',
        duration: Duration(minutes: 33, seconds: 13),
        movements: [
          ClassicalMovementItem(
            path: 'beethoven/01.flac',
            title: 'I. Allegro con brio',
            movementName: 'I. Allegro con brio',
            movementNo: 1,
            duration: Duration(minutes: 7, seconds: 21),
          ),
          ClassicalMovementItem(
            path: 'beethoven/02.flac',
            title: 'II. Andante con moto',
            movementName: 'II. Andante con moto',
            movementNo: 2,
            duration: Duration(minutes: 9, seconds: 48),
          ),
        ],
      ),
      onPlayWork: () => log('ClassicalRecordingCard.onPlayWork()'),
      onMovementTap: (m) =>
          log('ClassicalRecordingCard.onMovementTap(${m.path})'),
      onOpenAlbum: () => log('ClassicalRecordingCard.onOpenAlbum()'),
      onPerformerTap: (name) =>
          log('ClassicalRecordingCard.onPerformerTap($name)'),
    ),
  ),
  GalleryEntry(
    name: 'ClassicalPersonRecordingTile',
    group: 'Music',
    build: (context, log) => ClassicalPersonRecordingTile(
      item: const ClassicalPersonRecordingItem(
        recordingKey: 'rec-mahler5',
        role: 'conductor',
        workKey: 'mb:mahler5',
        workTitle: 'Symphony No. 5 in C-sharp minor',
        composer: 'Gustav Mahler',
        albumKey: 'alb-mahler5',
        albumTitle: 'Mahler: Symphony No. 5',
        year: 1987,
      ),
      onTap: (item) =>
          log('ClassicalPersonRecordingTile.onTap(${item.recordingKey})'),
    ),
  ),
  GalleryEntry(
    name: 'ClassicalWorkGroupHeader',
    group: 'Music',
    build: (context, log) => ClassicalWorkGroupHeader(
      workKey: 'mb:sym5',
      title: 'Symphony No. 5 in C minor, Op. 67',
      composer: 'Ludwig van Beethoven',
      onPlayWork: () => log('ClassicalWorkGroupHeader.onPlayWork()'),
      onOpenWork: () => log('ClassicalWorkGroupHeader.onOpenWork()'),
    ),
  ),
  GalleryEntry(
    name: 'GenreListTile',
    group: 'Music',
    build: (context, log) => GenreListTile(
      name: 'Jazz',
      trackCount: 312,
      onTap: (name) => log('GenreListTile.onTap($name)'),
    ),
  ),
  GalleryEntry(
    name: 'MusicSearchResults',
    group: 'Music',
    build: (context, log) => MusicSearchResults(
      query: 'blue',
      results: const [
        MusicSearchResult(
          track: MusicTrackItem(
            path: 'Miles Davis/Kind of Blue/02 Freddie Freeloader.flac',
            title: 'Freddie Freeloader',
            artist: 'Miles Davis',
            album: 'Kind of Blue',
            duration: Duration(minutes: 9, seconds: 46),
          ),
          snippet: 'Miles Davis — Kind of Blue',
        ),
        MusicSearchResult(
          track: MusicTrackItem(
            path: 'Joni Mitchell/Blue/01 All I Want.flac',
            title: 'All I Want',
            artist: 'Joni Mitchell',
            album: 'Blue',
            duration: Duration(minutes: 3, seconds: 34),
          ),
          snippet: 'Joni Mitchell — Blue',
        ),
      ],
      onTrackTap: (track) =>
          log('MusicSearchResults.onTrackTap(${track.path})'),
    ),
  ),
  GalleryEntry(
    name: 'MusicLibraryEmptyState',
    group: 'Music',
    build: (context, log) => SizedBox(
      height: 420,
      child: Row(
        children: [
          Expanded(
            child: MusicLibraryEmptyState(
              onUpload: () => log('MusicLibraryEmptyState.onUpload'),
            ),
          ),
          Expanded(
            child: MusicLibraryEmptyState(
              onUpload: () => log('MusicLibraryEmptyState.onUpload(admin)'),
              onScan: () => log('MusicLibraryEmptyState.onScan'),
            ),
          ),
          Expanded(
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: const MusicLibraryEmptyState(isScanning: true),
            ),
          ),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'ChatAttachmentTile',
    group: 'Chat',
    build: (context, log) {
      const files = [
        ChatAttachmentItem(
          id: 'cabin',
          name: 'cabin.jpg',
          mime: 'image/jpeg',
          size: 240 * 1024,
          kind: ChatAttachmentKind.image,
        ),
        ChatAttachmentItem(
          id: 'scan',
          name: 'scan.png',
          mime: 'image/png',
          size: 512,
          kind: ChatAttachmentKind.image,
        ),
        ChatAttachmentItem(
          id: 'clip',
          name: 'walk.mp4',
          mime: 'video/mp4',
          size: 12 * 1024 * 1024,
          kind: ChatAttachmentKind.video,
        ),
        ChatAttachmentItem(
          id: 'note',
          name: 'directions.pdf',
          mime: 'application/pdf',
          size: 1536,
          kind: ChatAttachmentKind.file,
        ),
      ];
      return Wrap(
        spacing: 16,
        runSpacing: 16,
        children: [
          for (final item in files)
            ChatAttachmentTile(
              item: item,
              thumbnailBuilder: (context, item) => item.id == 'cabin'
                  ? ColoredBox(
                      color: QuarkTokens.of(context).primary,
                      child: const SizedBox(width: 120, height: 80),
                    )
                  : null,
              onOpen: () => log('ChatAttachmentTile.onOpen(${item.id})'),
              onPlay: () => log('ChatAttachmentTile.onPlay(${item.id})'),
              onSaveToDevice: () =>
                  log('ChatAttachmentTile.onSaveToDevice(${item.id})'),
              onSaveToFiles: () =>
                  log('ChatAttachmentTile.onSaveToFiles(${item.id})'),
            ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkChatLayout',
    group: 'Chat',
    build: (context, log) => ChatLayoutDemo(log: log),
  ),
  GalleryEntry(
    name: 'QuarkBranchList',
    group: 'Chat',
    build: (context, log) {
      final now = DateTime.now();
      ChatMessageItem branch(
        String id,
        String body,
        Duration ago, {
        ChatMessageKind kind = ChatMessageKind.text,
        bool unread = false,
      }) => ChatMessageItem(
        id: id,
        authorId: 'bob',
        authorName: 'Bob Byron',
        authorLabel: 'Treasurer',
        sentAt: now.subtract(const Duration(days: 40)),
        body: body,
        kind: kind,
        branch: ChatBranchItem(
          replyCount: 4,
          lastReplyAt: now.subtract(ago),
          hasUnread: unread,
        ),
      );
      final branches = [
        branch('b1', 'The sink is leaking', Duration.zero, unread: true),
        branch(
          'b2',
          '',
          const Duration(hours: 5),
          kind: ChatMessageKind.deleted,
        ),
        branch('b3', 'Holiday plans', const Duration(days: 12)),
        branch('b4', 'Who has the projector?', const Duration(days: 30)),
      ];
      var expanded = false;
      return StatefulBuilder(
        builder: (context, setInner) => SizedBox(
          width: 360,
          height: 420,
          child: QuarkBranchList(
            branches: branches,
            quietBefore: now.subtract(const Duration(days: 7)),
            isQuietExpanded: expanded,
            onQuietExpandedChanged: (value) {
              log('QuarkBranchList.onQuietExpandedChanged($value)');
              setInner(() => expanded = value);
            },
            hasMore: true,
            onLoadMore: () => log('QuarkBranchList.onLoadMore'),
            onOpen: (id) => log('QuarkBranchList.onOpen($id)'),
          ),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkSavedMessageList',
    group: 'Chat',
    build: (context, log) {
      final now = DateTime.now();
      final saved = [
        ChatSavedItem(
          messageId: 's1',
          channelId: 'family',
          channelName: '#family',
          sentAt: now.subtract(const Duration(days: 3)),
          line: "Grandma's apple pie: 6 apples, 1 cup sugar, bake at 375",
        ),
        ChatSavedItem(
          messageId: 's2',
          channelId: 'dm_bob',
          channelName: 'Bob Byron',
          sentAt: now.subtract(const Duration(days: 40)),
          line: 'The new address is 12 Elm Street, apartment 4',
        ),
        // Still waiting for its channel's key.
        ChatSavedItem(
          messageId: 's3',
          channelId: 'garden',
          channelName: '#garden',
          sentAt: now.subtract(const Duration(days: 90)),
        ),
      ];
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          SizedBox(
            width: 360,
            height: 420,
            child: QuarkSavedMessageList(
              saved: saved,
              hasMore: true,
              onLoadMore: () => log('QuarkSavedMessageList.onLoadMore'),
              onOpen: (item) =>
                  log('QuarkSavedMessageList.onOpen(${item.messageId})'),
              onRemove: (id) => log('QuarkSavedMessageList.onRemove($id)'),
            ),
          ),
          SizedBox(
            width: 360,
            height: 420,
            child: QuarkSavedMessageList(
              saved: const [],
              onOpen: (item) =>
                  log('QuarkSavedMessageList.onOpen(${item.messageId})'),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkPinnedMessageList',
    group: 'Chat',
    build: (context, log) {
      final now = DateTime.now();
      final pins = [
        ChatPinnedItem(
          messageId: 'p1',
          authorName: 'Ada Lovelace',
          sentAt: now.subtract(const Duration(days: 5)),
          pinnedAt: now.subtract(const Duration(days: 2)),
          pinnedByName: 'Ada Lovelace',
          line: 'Guest Wi-Fi: cabin-guest / Password: cedar-brook-42',
        ),
        ChatPinnedItem(
          messageId: 'p2',
          authorName: 'Bob Byron',
          sentAt: now.subtract(const Duration(days: 14)),
          pinnedAt: now.subtract(const Duration(days: 7)),
          pinnedByName: 'Carol',
          line: 'Trash pickup moves to Thursday on holiday weeks',
        ),
        ChatPinnedItem(
          messageId: 'p3',
          authorName: 'Carol',
          sentAt: now.subtract(const Duration(days: 30)),
          pinnedAt: now.subtract(const Duration(days: 20)),
          pinnedByName: 'Ada Lovelace',
          waitingForKey: true,
        ),
      ];
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          SizedBox(
            width: 360,
            height: 420,
            child: QuarkPinnedMessageList(
              pins: pins,
              canPin: true,
              onOpen: (item) =>
                  log('QuarkPinnedMessageList.onOpen(${item.messageId})'),
              onUnpin: (id) => log('QuarkPinnedMessageList.onUnpin($id)'),
            ),
          ),
          SizedBox(
            width: 360,
            height: 420,
            child: QuarkPinnedMessageList(
              pins: const [],
              onOpen: (item) =>
                  log('QuarkPinnedMessageList.onOpen(${item.messageId})'),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkChannelResourceList',
    group: 'Chat',
    build: (context, log) {
      const resources = [
        ChatChannelResourceItem(
          id: 'r1',
          kind: ChatChannelResourceKind.sheet,
          label: 'Household Budget 2026',
          subtitle: 'Sheet · Added by Ada Lovelace',
        ),
        ChatChannelResourceItem(
          id: 'r2',
          kind: ChatChannelResourceKind.doc,
          label: 'Emergency Contacts & Plumber',
          subtitle: 'Document · Added by Bob Byron',
        ),
        ChatChannelResourceItem(
          id: 'r3',
          kind: ChatChannelResourceKind.album,
          label: 'Summer Cabin Trip',
          subtitle: 'Photo album · Added by Ada Lovelace',
          isUnavailable: true,
        ),
        ChatChannelResourceItem(
          id: 'r4',
          kind: ChatChannelResourceKind.locked,
          label: '',
          subtitle: 'Added by Carol',
          isLocked: true,
        ),
      ];
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          SizedBox(
            width: 360,
            height: 440,
            child: QuarkChannelResourceList(
              resources: resources,
              canManage: true,
              onAttach: () => log('QuarkChannelResourceList.onAttach()'),
              onSelect: (item) =>
                  log('QuarkChannelResourceList.onSelect(${item.id})'),
              onRemove: (id) => log('QuarkChannelResourceList.onRemove($id)'),
            ),
          ),
          SizedBox(
            width: 360,
            height: 440,
            child: QuarkChannelResourceList(
              resources: const [],
              onSelect: (item) =>
                  log('QuarkChannelResourceList.onSelect(${item.id})'),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkChatSystemNoticeList',
    group: 'Chat',
    build: (context, log) {
      const notices = [
        ChatSystemNoticeItem(
          id: 'n1',
          category: ChatSystemNoticeCategory.backup,
          summary: 'Snapshot backup completed (412 files copied).',
          formattedTime: 'Today · 09:15',
        ),
        ChatSystemNoticeItem(
          id: 'n2',
          category: ChatSystemNoticeCategory.updates,
          summary: 'System update v0.9.4 is staged and ready to apply.',
          formattedTime: 'Yesterday · 03:02',
        ),
        ChatSystemNoticeItem(
          id: 'n3',
          category: ChatSystemNoticeCategory.sharing,
          summary: 'A public share link was updated.',
          formattedTime: 'Dec 24 · 17:40',
        ),
        ChatSystemNoticeItem(
          id: 'n4',
          category: ChatSystemNoticeCategory.calendar,
          summary: 'The household calendar was updated.',
          formattedTime: 'Dec 23 · 11:05',
        ),
      ];
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          SizedBox(
            width: 360,
            height: 480,
            child: QuarkChatSystemNoticeList(
              notices: notices,
              canManage: true,
              hasMore: true,
              onOpenSettings: () =>
                  log('QuarkChatSystemNoticeList.onOpenSettings()'),
              onLoadOlder: () => log('QuarkChatSystemNoticeList.onLoadOlder()'),
            ),
          ),
          const SizedBox(
            width: 360,
            height: 360,
            child: QuarkChatSystemNoticeList(notices: []),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkChatNoticeSettingsForm',
    group: 'Chat',
    build: (context, log) {
      const channels = [
        ChatNoticeChannelOption(id: '1', name: 'general', isDefault: true),
        ChatNoticeChannelOption(id: '2', name: 'household-ops'),
      ];
      return SizedBox(
        width: 400,
        child: QuarkChatNoticeSettingsForm(
          enabled: true,
          selectedChannelId: '1',
          channels: channels,
          categories: const ChatNoticeCategoriesData(sharing: false),
          onEnabledChanged: (v) =>
              log('QuarkChatNoticeSettingsForm.onEnabledChanged($v)'),
          onChannelChanged: (id) =>
              log('QuarkChatNoticeSettingsForm.onChannelChanged($id)'),
          onCategoriesChanged: (c) => log(
            'QuarkChatNoticeSettingsForm.onCategoriesChanged('
            'backup=${c.backup}, updates=${c.updates}, '
            'sharing=${c.sharing}, calendar=${c.calendar})',
          ),
          onCancel: () => log('QuarkChatNoticeSettingsForm.onCancel()'),
          onSave: () => log('QuarkChatNoticeSettingsForm.onSave()'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBranchPanel',
    group: 'Chat',
    build: (context, log) {
      QuarkBranchPanel panel(ChatMessageItem? parent) => QuarkBranchPanel(
        parent: parent,
        onClose: () => log('QuarkBranchPanel.onClose'),
        messages: QuarkMessageList(
          messages: galleryBranchReplies,
          isBranch: true,
          onCopy: (id) => log('QuarkMessageList.onCopy($id)'),
        ),
        composer: QuarkMessageComposer(
          hintText: 'Reply',
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
          alsoToChannel: false,
          onAlsoToChannelChanged: (value) =>
              log('QuarkMessageComposer.onAlsoToChannelChanged($value)'),
        ),
      );
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          SizedBox(
            width: 360,
            height: 520,
            child: panel(galleryChatMessages.firstWhere((m) => m.id == 'm6')),
          ),
          // A deleted parent: its replies stay readable.
          SizedBox(width: 360, height: 520, child: panel(null)),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkBranchSuggestionBar',
    group: 'Chat',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkBranchSuggestionBar(
          suggestion: const ChatBranchSuggestionItem(
            rootMessageId: '12',
            rootAuthorName: 'Ada',
            replyCount: 3,
            rootPreview: 'The sink is leaking',
          ),
          onAccept: () => log('QuarkBranchSuggestionBar.onAccept(12)'),
          onDismiss: () => log('QuarkBranchSuggestionBar.onDismiss(12)'),
        ),
        QuarkBranchSuggestionBar(
          suggestion: const ChatBranchSuggestionItem(
            rootMessageId: '19',
            rootAuthorName: 'Bob',
            replyCount: 2,
            rootPreview: 'Dinner at 7?',
            isFromActiveReply: true,
          ),
          onAccept: () => log('QuarkBranchSuggestionBar.onAccept(19)'),
          onDismiss: () => log('QuarkBranchSuggestionBar.onDismiss(19)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkChannelList',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 280,
          height: 360,
          child: QuarkChannelList(
            serverName: 'Lovelace home',
            householdEmoji: galleryHouseholdEmoji,
            channels: galleryChatChannels,
            // Each with its newest message's text and time (#4675), and
            // one whose key has not arrived: a time and no text.
            directMessages: [
              ChatChannelItem(
                id: 'dm-grace',
                name: 'grace',
                isPrivate: true,
                isDirect: true,
                unreadCount: 2,
                isOnline: true,
                preview: 'Are we still on for the museum tomorrow?',
                lastActivity: DateTime.now().subtract(
                  const Duration(minutes: 12),
                ),
              ),
              ChatChannelItem(
                id: 'dm-trip',
                name: 'bob, cy, grace',
                roomPeople: const [
                  ChatRoomPersonItem(id: '2', name: 'bob', isTalking: true),
                  ChatRoomPersonItem(id: '3', name: 'cy'),
                ],
                isPrivate: true,
                isDirect: true,
                preview:
                    ':our-dog: Photos from the lake are in the shared folder',
                lastActivity: DateTime.now().subtract(const Duration(days: 3)),
              ),
              ChatChannelItem(
                id: 'dm-cy',
                name: 'cy',
                isPrivate: true,
                isDirect: true,
                lastActivity: DateTime.now().subtract(const Duration(days: 40)),
              ),
            ],
            selectedChannelId: 'family',
            onSelect: (id) => log('QuarkChannelList.onSelect($id)'),
          ),
        ),
        SizedBox(
          width: 280,
          height: 320,
          child: QuarkChannelList(
            serverName: 'As an admin',
            channels: [
              ...galleryChatChannels,
              const ChatChannelItem(
                id: 'school',
                name: 'school',
                areaId: 'kids',
                unreadCount: 2,
              ),
            ],
            areas: const [
              ChatChannelAreaItem(id: 'kids', name: 'Kids'),
              ChatChannelAreaItem(
                id: 'projects',
                name: 'Projects',
                isCollapsed: true,
                unreadCount: 1,
              ),
            ],
            canManageAreas: true,
            onToggleAreaCollapsed: (id) =>
                log('QuarkChannelList.onToggleAreaCollapsed($id)'),
            onManageAreas: () => log('QuarkChannelList.onManageAreas()'),
            onManageHouseholdChat: () =>
                log('QuarkChannelList.onManageHouseholdChat()'),
            otherChannels: const [
              ChatChannelItem(id: 'payroll', name: 'payroll', isPrivate: true),
            ],
            onSelect: (id) => log('QuarkChannelList.onSelect($id)'),
          ),
        ),
        const SizedBox(
          width: 280,
          height: 240,
          child: QuarkChannelList(
            serverName: 'Loading',
            channels: [],
            isLoading: true,
          ),
        ),
        const SizedBox(
          width: 280,
          height: 240,
          child: QuarkChannelList(
            serverName: 'Failed',
            channels: [],
            error: "Couldn't load the channels.",
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkChannelDialog',
    group: 'Chat',
    build: (context, log) => QuarkChannelDialog(
      title: 'New channel',
      submitLabel: 'Create',
      nameMaxLength: 64,
      topicMaxLength: 512,
      onAudienceChanged: (audience) =>
          log('QuarkChannelDialog.onAudienceChanged(${audience.name})'),
      onAnonymousChanged: (anonymous) =>
          log('QuarkChannelDialog.onAnonymousChanged($anonymous)'),
      slowModeSeconds: 60,
      onSlowModeChanged: (seconds) =>
          log('QuarkChannelDialog.onSlowModeChanged($seconds)'),
      onSubmit: (name, topic) =>
          log('QuarkChannelDialog.onSubmit($name, $topic)'),
      onCancel: () => log('QuarkChannelDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkChannelDialog (edit)',
    group: 'Chat',
    build: (context, log) => QuarkChannelDialog(
      title: 'Edit #design',
      submitLabel: 'Save',
      initialName: 'design',
      initialTopic: 'Mockups and reviews',
      nameMaxLength: 64,
      topicMaxLength: 512,
      areas: const [
        ChatChannelAreaItem(id: '1', name: 'Home'),
        ChatChannelAreaItem(id: '2', name: 'Projects'),
      ],
      selectedAreaId: '2',
      onAreaChanged: (areaId) =>
          log('QuarkChannelDialog.onAreaChanged($areaId)'),
      showHistory: false,
      onShowHistoryChanged: (show) =>
          log('QuarkChannelDialog.onShowHistoryChanged($show)'),
      onSubmit: (name, topic) =>
          log('QuarkChannelDialog.onSubmit($name, $topic)'),
      onCancel: () => log('QuarkChannelDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkManageAreasList',
    group: 'Chat',
    build: (context, log) => SizedBox(
      width: 420,
      child: QuarkManageAreasList(
        areas: const [
          ChatChannelAreaItem(id: '1', name: 'Home'),
          ChatChannelAreaItem(id: '2', name: 'Kids'),
          ChatChannelAreaItem(id: '3', name: 'Projects'),
        ],
        onCreate: () => log('QuarkManageAreasList.onCreate()'),
        onRename: (a) => log('QuarkManageAreasList.onRename(${a.id})'),
        onMoveUp: (id) => log('QuarkManageAreasList.onMoveUp($id)'),
        onMoveDown: (id) => log('QuarkManageAreasList.onMoveDown($id)'),
        onDelete: (a) => log('QuarkManageAreasList.onDelete(${a.id})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkRetentionDialog',
    group: 'Chat',
    // The choice lives here, as it lives in the app's page.
    build: (context, log) {
      var days = 0;
      var custom = false;
      return StatefulBuilder(
        builder: (context, setState) => QuarkRetentionDialog(
          currentDays: 0,
          selectedDays: days,
          isCustom: custom,
          onChanged: (value, {required isCustom}) {
            log('QuarkRetentionDialog.onChanged($value, custom: $isCustom)');
            setState(() {
              days = value;
              custom = isCustom;
            });
          },
          onSave: () => log('QuarkRetentionDialog.onSave($days)'),
          onCancel: () => log('QuarkRetentionDialog.onCancel'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkRetentionWarningDialog',
    group: 'Chat',
    build: (context, log) => QuarkRetentionWarningDialog(
      days: 30,
      onConfirm: () => log('QuarkRetentionWarningDialog.onConfirm'),
      onCancel: () => log('QuarkRetentionWarningDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkStartConversationDialog',
    group: 'Chat',
    build: (context, log) => QuarkStartConversationDialog(
      people: const [
        PrincipalItem(kind: PrincipalKind.user, id: 8, name: 'bob'),
        PrincipalItem(kind: PrincipalKind.user, id: 9, name: 'cy'),
      ],
      onSelected: (person) =>
          log('QuarkStartConversationDialog.onSelected(${person.name})'),
      onStart: () => log('QuarkStartConversationDialog.onStart'),
      onCancel: () => log('QuarkStartConversationDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkForwardDialog',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        QuarkForwardDialog(
          destinations: const [
            ChatChannelItem(id: '1', name: 'general'),
            ChatChannelItem(id: '2', name: 'family', isPrivate: true),
            ChatChannelItem(id: '3', name: 'announcements'),
            ChatChannelItem(id: '4', name: 'bob', isDirect: true),
          ],
          unavailable: const {'3': 'Slow mode: you can post again at 10:05.'},
          onSelected: (item) =>
              log('QuarkForwardDialog.onSelected(${item.name})'),
          onCancel: () => log('QuarkForwardDialog.onCancel'),
        ),
        QuarkForwardDialog(
          destinations: const [
            ChatChannelItem(id: '1', name: 'general'),
            ChatChannelItem(id: '4', name: 'bob', isDirect: true),
          ],
          sendingId: '4',
          error: "Couldn't forward the message.",
          onSelected: (item) =>
              log('QuarkForwardDialog.onSelected(${item.name})'),
          onCancel: () => log('QuarkForwardDialog.onCancel'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkDeleteChannelDialog',
    group: 'Chat',
    build: (context, log) => QuarkDeleteChannelDialog(
      channelName: 'family',
      onConfirm: () => log('QuarkDeleteChannelDialog.onConfirm'),
      onCancel: () => log('QuarkDeleteChannelDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkEncryptionNotice',
    group: 'Chat',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final status in ChatEncryptionStatus.values)
          QuarkEncryptionNotice(
            status: status,
            onCheckAgain: () => log('QuarkEncryptionNotice.onCheckAgain'),
            onLearnMore: () => log('QuarkEncryptionNotice.onLearnMore'),
          ),
        QuarkEncryptionNotice(
          status: ChatEncryptionStatus.waitingForKey,
          isChecking: true,
          onCheckAgain: () => log('QuarkEncryptionNotice.onCheckAgain'),
        ),
        QuarkEncryptionNotice(
          status: ChatEncryptionStatus.waitingForKey,
          onRegenerate: () => log('QuarkEncryptionNotice.onRegenerate'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkEncryptionHelpDialog',
    group: 'Chat',
    build: (context, log) => QuarkEncryptionHelpDialog(
      onClose: () => log('QuarkEncryptionHelpDialog.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkIdentityVerifyDialog',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        for (final status in ChatMemberTrustStatus.values)
          QuarkIdentityVerifyDialog(
            memberName: 'Bob',
            status: status,
            safetyNumber:
                '01234 56789 01234 56789 01234 56789 '
                '01234 56789 01234 56789 01234 56789',
            onCopy: (text) async => log('QuarkIdentityVerifyDialog.onCopy'),
            onMarkVerified: () =>
                log('QuarkIdentityVerifyDialog.onMarkVerified(${status.name})'),
            onClearVerification: () =>
                log('QuarkIdentityVerifyDialog.onClearVerification'),
            onCancel: () =>
                log('QuarkIdentityVerifyDialog.onCancel(${status.name})'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkIdentityWarningBanner',
    group: 'Chat',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkIdentityWarningBanner(
          memberNames: const ['Bob'],
          onReview: () => log('QuarkIdentityWarningBanner.onReview(single)'),
        ),
        QuarkIdentityWarningBanner(
          memberNames: const ['Bob', 'Carol'],
          onReview: () => log('QuarkIdentityWarningBanner.onReview(multiple)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ChatOutboxDeliveryMark',
    group: 'Chat',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const ChatOutboxDeliveryMark(
          id: 'waiting',
          state: ChatOutboxDeliveryState.waiting,
        ),
        const SizedBox(height: 8),
        const ChatOutboxDeliveryMark(
          id: 'sending',
          state: ChatOutboxDeliveryState.sending,
        ),
        const SizedBox(height: 8),
        const ChatOutboxDeliveryMark(
          id: 'sent',
          state: ChatOutboxDeliveryState.sent,
        ),
        const SizedBox(height: 8),
        ChatOutboxDeliveryMark(
          id: 'failed',
          state: ChatOutboxDeliveryState.failed,
          onTap: () => log('ChatOutboxDeliveryMark(failed).onTap'),
        ),
        const SizedBox(height: 8),
        const ChatOutboxDeliveryMark(
          id: 'paused',
          state: ChatOutboxDeliveryState.paused,
          label: "Paused until you review Bob's encryption key.",
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkChatScheduleSheet',
    group: 'Chat',
    build: (context, log) {
      final baseNow = DateTime(2026, 12, 25, 14, 30);
      return QuarkChatScheduleSheet(
        now: () => baseNow,
        subtitle:
            'Stays on this device until it sends. Your Quark never sees it early.',
        presets: QuarkChatScheduleSheet.deliverLaterPresets(baseNow),
        onSelect: (when) => log('QuarkChatScheduleSheet.onSelect($when)'),
      );
    },
  ),
  GalleryEntry(
    name: 'ChatOutboxRow',
    group: 'Chat',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChatOutboxRow(
          item: const ChatOutboxItem(
            id: 'scheduled',
            text: 'Happy birthday! Opening gifts after breakfast',
            state: ChatOutboxItemState.scheduled,
            statusLabel: 'Scheduled for tomorrow, 08:00',
            canSendNow: true,
            canEdit: true,
          ),
          onSendNow: () => log('ChatOutboxRow(scheduled).onSendNow'),
          onEdit: () => log('ChatOutboxRow(scheduled).onEdit'),
          onCancel: () => log('ChatOutboxRow(scheduled).onCancel'),
        ),
        ChatOutboxRow(
          item: const ChatOutboxItem(
            id: 'queued',
            text: 'Picking up groceries on the way home',
            state: ChatOutboxItemState.queued,
            statusLabel: 'Waiting to send',
            writtenLabel: 'Written 2:14 PM',
            canEdit: true,
            attachments: [
              ChatOutboxAttachmentBadge(
                id: 'att-1',
                name: 'shopping-list.jpg',
                sizeLabel: '1.2 MB',
              ),
            ],
          ),
          onEdit: () => log('ChatOutboxRow(queued).onEdit'),
          onCancel: () => log('ChatOutboxRow(queued).onCancel'),
        ),
        ChatOutboxRow(
          item: const ChatOutboxItem(
            id: 'paused',
            text: 'Did you get the spare keys?',
            state: ChatOutboxItemState.paused,
            statusLabel: "Paused until you review Bob's encryption key.",
            canEdit: true,
          ),
          onEdit: () => log('ChatOutboxRow(paused).onEdit'),
          onCancel: () => log('ChatOutboxRow(paused).onCancel'),
        ),
        ChatOutboxRow(
          item: const ChatOutboxItem(
            id: 'sending',
            text: 'Uploading holiday photos',
            state: ChatOutboxItemState.sending,
            statusLabel: 'Uploading attachment (60%)…',
            uploadProgress: 0.6,
            attachments: [
              ChatOutboxAttachmentBadge(
                id: 'att-2',
                name: 'beach.jpg',
                sizeLabel: '3.4 MB',
                progress: 0.6,
              ),
            ],
          ),
          onCancel: () => log('ChatOutboxRow(sending).onCancel'),
        ),
        const ChatOutboxRow(
          item: ChatOutboxItem(
            id: 'sent',
            text: 'Arrived safely!',
            state: ChatOutboxItemState.sent,
            statusLabel: 'Sent',
          ),
        ),
        ChatOutboxRow(
          item: const ChatOutboxItem(
            id: 'failed',
            text: 'Message that could not be delivered',
            state: ChatOutboxItemState.failed,
            error: "Couldn't send. Tap to try again",
            canEdit: true,
          ),
          onRetry: () => log('ChatOutboxRow(failed).onRetry'),
          onEdit: () => log('ChatOutboxRow(failed).onEdit'),
          onCancel: () => log('ChatOutboxRow(failed).onCancel'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ChatOutboxOfflineBanner',
    group: 'Chat',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChatOutboxOfflineBanner(
          message:
              "Can't reach your Quark. Messages you send will wait until you reconnect.",
          pendingLabel: '2 waiting to send',
          onTryAgain: () => log('ChatOutboxOfflineBanner.onTryAgain'),
        ),
        const SizedBox(height: 8),
        ChatOutboxOfflineBanner(
          message:
              "Can't reach your Quark. Messages you send will wait until you reconnect.",
          detail:
              'Messages you send while offline will send when you reconnect, as long as this tab stays open.',
          isBusy: true,
          onTryAgain: () => log('ChatOutboxOfflineBanner(busy).onTryAgain'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkMessageList',
    group: 'Chat',
    build: (context, log) {
      QuarkMessageList full() => QuarkMessageList(
        messages: galleryChatMessages,
        hasMore: true,
        onLoadOlder: () => log('QuarkMessageList.onLoadOlder'),
        permissions: ChatPermissionPreset.moderator.permissions,
        currentUserId: galleryChatUserId,
        mentionNames: const ['ada', 'bob', 'eve'],
        mentionEveryoneAuthorIds: const {'bob'},
        currentUserName: galleryChatUserId,
        householdEmoji: galleryHouseholdEmoji,
        onCopy: (id) => log('QuarkMessageList.onCopy($id)'),
        onForward: (id) => log('QuarkMessageList.onForward($id)'),
        onOpenBranch: (id) => log('QuarkMessageList.onOpenBranch($id)'),
        onDelete: (id) => log('QuarkMessageList.onDelete($id)'),
        onReact: (id, emoji) => log('QuarkMessageList.onReact($id, $emoji)'),
        onOpenLink: (uri) => log('QuarkMessageList.onOpenLink($uri)'),
        onCopyCode: (code) async => log('QuarkMessageList.onCopyCode($code)'),
        onAnswerPoll: (id, answer) =>
            log('QuarkMessageList.onAnswerPoll($id, ${answer.choices})'),
        onClosePoll: (id) => log('QuarkMessageList.onClosePoll($id)'),
        onExportPoll: (id) => log('QuarkMessageList.onExportPoll($id)'),
        onEncryptionHelp: () => log('QuarkMessageList.onEncryptionHelp'),
        onOpenAttachment: (id, item) =>
            log('QuarkMessageList.onOpenAttachment($id, ${item.id})'),
        onPlayAttachment: (id, item) =>
            log('QuarkMessageList.onPlayAttachment($id, ${item.id})'),
        onSaveAttachmentsToDevice: (id, items) => log(
          'QuarkMessageList.onSaveAttachmentsToDevice($id, ${items.length})',
        ),
        onSaveAttachmentsToFiles: (id, items) => log(
          'QuarkMessageList.onSaveAttachmentsToFiles($id, ${items.length})',
        ),
        onSaveVoicesFrom: (id) => log('QuarkMessageList.onSaveVoicesFrom($id)'),
        roomButtonBuilder: (context, id) => TextButton(
          onPressed: () => log('QuarkMessageList.roomButtonBuilder($id)'),
          child: const Text('Join'),
        ),
        thumbnailBuilder: (context, item) => ColoredBox(
          color: QuarkTokens.of(context).primary,
          child: const SizedBox(width: 120, height: 80),
        ),
      );
      final touch = Theme.of(context).copyWith(platform: TargetPlatform.iOS);
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          SizedBox(width: 480, height: 520, child: full()),
          // The touch presentation: a long press lifts the message over a
          // blurred page, with the emoji above it and its actions under it.
          SizedBox(
            width: 360,
            height: 520,
            child: Theme(data: touch, child: full()),
          ),
          // The same under reduced motion: the menu fades in with no lift.
          SizedBox(
            width: 360,
            height: 520,
            child: Theme(
              data: touch,
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: full(),
              ),
            ),
          ),
          // Markdown, formatted (#4408), at a phone's width.
          SizedBox(
            width: 360,
            height: 520,
            child: QuarkMessageList(
              messages: galleryChatFormattedMessages,
              mentionNames: const ['ada', 'bob', 'eve'],
              currentUserName: 'bob',
              onOpenLink: (uri) => log('QuarkMessageList.onOpenLink($uri)'),
              onCopyCode: (code) async =>
                  log('QuarkMessageList.onCopyCode($code)'),
            ),
          ),
          SizedBox(
            width: 320,
            height: 240,
            child: QuarkMessageList(
              messages: galleryChatMessages,
              error: "Couldn't load older messages.",
              onLoadOlder: () => log('QuarkMessageList.onLoadOlder'),
            ),
          ),
          const SizedBox(
            width: 320,
            height: 240,
            child: QuarkMessageList(messages: []),
          ),
          SizedBox(
            width: 320,
            height: 240,
            child: QuarkMessageList(
              messages: galleryChatMessages,
              permissions: const {ChatPermission.manageMembers},
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkPollCard',
    group: 'Chat',
    build: (context, log) {
      void answer(ChatPollAnswer a) => log(
        'QuarkPollCard.onAnswer(${a.choices}, ${a.text}, '
        '${a.number}, ${a.date}, ${a.rating}, parts ${a.parts.length})',
      );
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          SizedBox(
            width: 420,
            child: QuarkPollCard(
              id: 'open',
              poll: galleryPoll,
              onAnswer: answer,
              onClose: () => log('QuarkPollCard.onClose'),
              onExport: () => log('QuarkPollCard.onExport'),
            ),
          ),
          for (final (id, plan) in [
            (
              'plan',
              ChatPlanItem(
                title: 'Picnic',
                time: (
                  start: DateTime(2026, 11, 8, 13),
                  end: DateTime(2026, 11, 8, 15),
                  allDay: false,
                ),
                location: 'Riverside Park',
                movedFrom: (
                  start: DateTime(2026, 11, 7, 13),
                  end: DateTime(2026, 11, 7, 15),
                  allDay: false,
                ),
                names: const [
                  ['ada', 'bob'],
                  ['cy'],
                ],
              ),
            ),
            (
              'plan_canceled',
              ChatPlanItem(
                title: 'Yard sale',
                time: (
                  start: DateTime(2026, 11, 14),
                  end: DateTime(2026, 11, 15),
                  allDay: true,
                ),
                isCanceled: true,
              ),
            ),
          ])
            SizedBox(
              width: 340,
              child: QuarkPollCard(
                id: id,
                poll: ChatPollItem(
                  prompt: 'Are you coming?',
                  options: const ['Coming', 'Maybe', "Can't"],
                  counts: plan.isCanceled ? const [] : const [2, 1, 0],
                  responseCount: plan.isCanceled ? 0 : 3,
                  allowChange: true,
                  plan: plan,
                ),
                onAnswer: answer,
                onOpenPlan: () => log('QuarkPollCard.onOpenPlan'),
              ),
            ),
          SizedBox(
            width: 320,
            child: QuarkPollCard(
              id: 'multiple',
              poll: ChatPollItem(
                prompt: 'What should we bring?',
                type: ChatPollType.multiple,
                options: const ['Snacks', 'Board games', 'Firewood'],
                anonymous: true,
                closesAt: DateTime(2026, 11, 7, 18),
              ),
              onAnswer: answer,
            ),
          ),
          SizedBox(
            width: 320,
            child: QuarkPollCard(
              id: 'text',
              poll: const ChatPollItem(
                prompt: 'Any ideas for dinner?',
                type: ChatPollType.text,
                textAnswers: ['Chili', 'Pizza on the grill'],
                responseCount: 2,
              ),
              onAnswer: answer,
              onExport: () => log('QuarkPollCard.onExport'),
            ),
          ),
          SizedBox(
            width: 320,
            child: QuarkPollCard(
              id: 'hidden',
              poll: const ChatPollItem(
                prompt: 'Best photo of the trip?',
                options: ['Lake', 'Summit'],
                resultsAfterClose: true,
                resultsVisible: false,
                myAnswer: ChatPollAnswer(choices: [1]),
              ),
              onAnswer: answer,
              onExport: () => log('QuarkPollCard.onExport'),
            ),
          ),
          SizedBox(
            width: 320,
            child: QuarkPollCard(
              id: 'rating',
              poll: const ChatPollItem(
                prompt: 'How was the trip?',
                type: ChatPollType.rating,
                scale: 5,
                ratingCounts: [0, 1, 0, 3, 2],
                responseCount: 6,
                allowChange: true,
              ),
              onAnswer: answer,
            ),
          ),
          SizedBox(
            width: 360,
            child: QuarkPollCard(
              id: 'several',
              poll: const ChatPollItem(
                prompt: 'How many people?',
                type: ChatPollType.number,
                responseCount: 2,
                questions: [
                  ChatPollQuestionItem(
                    prompt: 'How many people?',
                    type: ChatPollType.number,
                    textAnswers: ['2', '4'],
                  ),
                  ChatPollQuestionItem(
                    prompt: 'Which day?',
                    type: ChatPollType.date,
                    textAnswers: ['2026-11-08', '2026-11-15'],
                  ),
                ],
              ),
              onAnswer: answer,
              onExport: () => log('QuarkPollCard.onExport'),
            ),
          ),
          SizedBox(
            width: 320,
            child: QuarkPollCard(
              id: 'closed',
              poll: const ChatPollItem(
                prompt: 'Which weekend works for the cabin?',
                options: ['Nov 8', 'Nov 15', 'Nov 22'],
                counts: [4, 1, 0],
                responseCount: 5,
                isClosed: true,
              ),
              onExport: () => log('QuarkPollCard.onExport'),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkPollEditor',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        FramedViewport(
          width: 480,
          height: 700,
          child: Material(
            child: PollEditorDemo(
              initial: const ChatPollDraft(
                prompt: 'Which weekend works for the cabin?',
                options: ['Nov 8', 'Nov 15'],
              ),
              log: log,
            ),
          ),
        ),
        FramedViewport(
          width: 390,
          height: 700,
          child: Material(
            child: PollEditorDemo(initial: const ChatPollDraft(), log: log),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkRoomPeople',
    group: 'Chat',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        const QuarkRoomPeople(people: [galleryRoomListener]),
        const QuarkRoomPeople(people: galleryRoomPeople),
        const QuarkRoomPeople(people: galleryRoomPeople, maxShown: 2),
        // Under reduced motion the ring holds still.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: const QuarkRoomPeople(people: galleryRoomPeople),
        ),
        // An empty room draws nothing.
        const QuarkRoomPeople(people: []),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkRoomButton',
    group: 'Chat',
    build: (context, log) => Wrap(
      children: [
        for (final state in ChatRoomButtonState.values)
          QuarkRoomButton(
            state: state,
            unavailableReason: 'Voice is off on this Quark.',
            onJoin: () => log('QuarkRoomButton.onJoin'),
            onLeave: () => log('QuarkRoomButton.onLeave'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkRoomNotice',
    group: 'Chat',
    build: (context, log) => const QuarkRoomNotice(
      message:
          "This browser can't encrypt voice, so you can't join from here. "
          'Use the app.',
    ),
  ),
  GalleryEntry(
    name: 'QuarkMicrophoneList',
    group: 'Chat',
    build: (context, log) => SizedBox(
      width: 320,
      child: QuarkMicrophoneList(
        microphones: const [
          ChatMicrophoneItem(id: 'built_in', name: 'MacBook Pro Microphone'),
          ChatMicrophoneItem(id: 'headset', name: 'USB Headset'),
        ],
        selectedId: 'headset',
        onSelected: (id) => log('QuarkMicrophoneList.onSelected($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkRoomBar',
    group: 'Chat',
    build: (context, log) => Column(
      spacing: 16,
      children: [
        for (final (names, isMuted, canTalk, isReconnecting, hasOutput)
            in const [
              (<String>[], false, true, false, false),
              (['Ada'], false, true, false, true),
              (['Ada', 'Sam'], true, true, false, true),
              (['Ada', 'Sam', 'Bob'], false, false, false, true),
              (<String>[], false, true, true, true),
            ])
          QuarkRoomBar(
            title: '#general',
            talkingNames: names,
            isMuted: isMuted,
            canTalk: canTalk,
            isReconnecting: isReconnecting,
            onMutedChanged: (muted) =>
                log('QuarkRoomBar.onMutedChanged($muted)'),
            onLeave: () => log('QuarkRoomBar.onLeave'),
            onOpen: () => log('QuarkRoomBar.onOpen'),
            onChooseMicrophone: hasOutput
                ? null
                : () => log('QuarkRoomBar.onChooseMicrophone'),
            isCameraOn: isMuted,
            onCameraChanged: (on) => log('QuarkRoomBar.onCameraChanged($on)'),
            soundOutput: hasOutput
                ? QuarkBarIconButton(
                    icon: QuarkIcons.volume_up,
                    tooltip: 'Sound output',
                    onPressed: () => log('QuarkRoomBar.soundOutput'),
                  )
                : null,
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkCameraList',
    group: 'Chat',
    build: (context, log) => SizedBox(
      width: 320,
      child: QuarkCameraList(
        cameras: const [
          (id: 'built_in', name: 'FaceTime HD Camera'),
          (id: 'usb', name: 'USB camera'),
        ],
        selectedId: 'usb',
        onSelected: (id) => log('QuarkCameraList.onSelected($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkRoomPicture',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 16,
      runSpacing: 16,
      children: [
        for (final (index, person) in galleryRoomPeople.take(3).indexed)
          SizedBox(
            width: 240,
            height: 135,
            child: QuarkRoomPicture(
              item: ChatRoomPictureItem(person: person, isShowing: index != 1),
              pictureBuilder: (context, id) =>
                  ColoredBox(color: QuarkTokens.of(context).input),
              onChooseCamera: index == 2
                  ? () => log('QuarkRoomPicture.onChooseCamera')
                  : null,
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkRoomPictures',
    group: 'Chat',
    build: (context, log) => SizedBox(
      height: 480,
      child: QuarkRoomPictures(
        pictures: [
          for (final (index, person) in galleryRoomPeople.indexed)
            ChatRoomPictureItem(
              person: person,
              isShowing: index != 1,
              isOwn: index == 0,
            ),
        ],
        pictureBuilder: (context, id) =>
            ColoredBox(color: QuarkTokens.of(context).input),
        onChooseCamera: () => log('QuarkRoomPictures.onChooseCamera'),
        child: const Center(child: Text('Messages')),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkRoomPanel',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        const SizedBox(
          width: 320,
          child: QuarkRoomPanel(people: galleryRoomPeople),
        ),
        // For someone who may take the others out.
        SizedBox(
          width: 320,
          child: QuarkRoomPanel(
            people: const [
              ...galleryRoomPeople,
              ChatRoomPersonItem(id: 'you', name: 'You', isYou: true),
            ],
            onRemove: (id) => log('QuarkRoomPanel.onRemove($id)'),
          ),
        ),
        const SizedBox(width: 320, child: QuarkRoomPanel(people: [])),
        const SizedBox(
          width: 320,
          child: QuarkRoomPanel(people: [], isLoading: true),
        ),
        const SizedBox(
          width: 320,
          child: QuarkRoomPanel(
            people: [],
            error: "Couldn't load who is in voice.",
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkVoiceMessage',
    group: 'Chat',
    build: (context, log) {
      const voice = ChatVoiceItem(
        duration: Duration(seconds: 65),
        levels: [0.2, 0.6, 1, 0.7, 0.3, 0.5, 0.9, 0.4, 0.1, 0.8, 0.6, 0.2],
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          for (final (id, position, isPlaying, isLoading) in const [
            ('new', Duration.zero, false, false),
            ('loading', Duration.zero, false, true),
            ('playing', Duration(seconds: 20), true, false),
          ])
            QuarkVoiceMessage(
              id: id,
              voice: voice,
              position: position,
              isPlaying: isPlaying,
              isLoading: isLoading,
              onTogglePlay: () => log('QuarkVoiceMessage.onTogglePlay($id)'),
              onSeek: (to) => log('QuarkVoiceMessage.onSeek($id, $to)'),
            ),
          for (final (id, isPicked) in const [('in', true), ('out', false)])
            QuarkVoiceMessage(
              id: id,
              voice: voice,
              onTogglePlay: () => log('QuarkVoiceMessage.onTogglePlay($id)'),
              onSeek: (to) => log('QuarkVoiceMessage.onSeek($id, $to)'),
              onPick: () => log('QuarkVoiceMessage.onPick($id)'),
              isPicked: isPicked,
            ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkVoiceRangeBar',
    group: 'Chat',
    build: (context, log) => Column(
      spacing: 16,
      children: [
        for (final (isSaving, progress) in const [
          (false, null),
          (true, 0.4),
          (true, null),
        ])
          QuarkVoiceRangeBar(
            count: 14,
            duration: const Duration(hours: 1, minutes: 5),
            isSaving: isSaving,
            progress: progress,
            onSaveToDevice: () => log('QuarkVoiceRangeBar.onSaveToDevice'),
            onSaveToFiles: () => log('QuarkVoiceRangeBar.onSaveToFiles'),
            onCancel: isSaving && progress == null
                ? null
                : () => log('QuarkVoiceRangeBar.onCancel'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkMessageComposer',
    group: 'Chat',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkMessageComposer(
          hintText: 'Message #general, @ to mention, everyone included',
          permissions: ChatPermissionPreset.moderator.permissions,
          mentionNames: const ['ada', 'bob', 'eve'],
          mentionLabels: const {'bob': 'Bobby Lee'},
          householdEmoji: galleryHouseholdEmoji,
          onAddEmoji: () => log('QuarkMessageComposer.onAddEmoji'),
          onRemoveEmoji: (name) =>
              log('QuarkMessageComposer.onRemoveEmoji($name)'),
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
          onAttach: () => log('QuarkMessageComposer.onAttach'),
        ),
        const SizedBox(height: 16),
        QuarkMessageComposer(
          hintText: 'On a phone, attach offers File or Photo or video',
          permissions: ChatPermissionPreset.member.permissions,
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
          onAttach: () => log('QuarkMessageComposer.onAttach'),
          onAttachMedia: () => log('QuarkMessageComposer.onAttachMedia'),
        ),
        const SizedBox(height: 16),
        QuarkMessageComposer(
          hintText: 'A picked file waits here until send',
          permissions: ChatPermissionPreset.member.permissions,
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
          onAttach: () => log('QuarkMessageComposer.onAttach'),
          attachment: const ChatAttachmentItem(
            id: 'staged',
            name: 'quarterly-report.pdf',
            mime: 'application/pdf',
            size: 245760,
            kind: ChatAttachmentKind.file,
          ),
          onRemoveAttachment: () =>
              log('QuarkMessageComposer.onRemoveAttachment'),
        ),
        const SizedBox(height: 16),
        // A phone's width: the buttons share one menu.
        SizedBox(
          width: 360,
          child: QuarkMessageComposer(
            hintText: 'Message #general',
            permissions: ChatPermissionPreset.member.permissions,
            onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
            onAttach: () => log('QuarkMessageComposer.onAttach'),
            onNewPoll: () => log('QuarkMessageComposer.onNewPoll'),
            onPlanEvent: () => log('QuarkMessageComposer.onPlanEvent'),
            onScheduleSend: (text) {
              log('QuarkMessageComposer.onScheduleSend($text)');
              return false;
            },
          ),
        ),
        const SizedBox(height: 16),
        QuarkMessageComposer(
          hintText: 'The microphone records a voice message',
          permissions: ChatPermissionPreset.member.permissions,
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
          onStartRecording: () => log('QuarkMessageComposer.onStartRecording'),
        ),
        const SizedBox(height: 16),
        QuarkMessageComposer(
          permissions: ChatPermissionPreset.member.permissions,
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
          recording: const ChatVoiceRecordingItem(
            elapsed: Duration(seconds: 42),
            level: 0.6,
          ),
          onStartRecording: () => log('QuarkMessageComposer.onStartRecording'),
          onSendRecording: () => log('QuarkMessageComposer.onSendRecording'),
          onDiscardRecording: () =>
              log('QuarkMessageComposer.onDiscardRecording'),
        ),
        const SizedBox(height: 16),
        QuarkMessageComposer(
          permissions: ChatPermissionPreset.viewer.permissions,
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
        ),
        const SizedBox(height: 16),
        QuarkMessageComposer(
          permissions: ChatPermissionPreset.member.permissions,
          isWaitingForKey: true,
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
        ),
        const SizedBox(height: 16),
        QuarkMessageComposer(
          permissions: const {ChatPermission.manageMembers},
          onSend: (text) => log('QuarkMessageComposer.onSend($text)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ChatEmojiPicker',
    group: 'Chat',
    build: (context, log) => ChatEmojiPicker(
      messageId: 'gallery',
      title: 'Emoji',
      householdEmoji: galleryHouseholdEmoji,
      onAddEmoji: () => log('ChatEmojiPicker.onAddEmoji'),
      onRemoveEmoji: (name) => log('ChatEmojiPicker.onRemoveEmoji($name)'),
      onPick: (emoji) => log('ChatEmojiPicker.onPick($emoji)'),
      onPickSticker: (sticker) =>
          log('ChatEmojiPicker.onPickSticker(${sticker.id})'),
      onClose: () => log('ChatEmojiPicker.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'ChatPreviewText',
    group: 'Chat',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final text in [
          'Walk :our-dog: at noon?',
          'Nobody has added :no-such-dog:',
          'Too long for its line: ${':our-dog: ' * 30}',
        ])
          ChatPreviewText(text, householdEmoji: galleryHouseholdEmoji),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ChatHouseholdEmojiImage',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 16,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final size in [18.0, 32.0, 48.0])
          ChatHouseholdEmojiImage(
            name: 'our-dog',
            image: galleryHouseholdEmoji['our-dog']!,
            size: size,
          ),
        // A picture this device can't read shows the name.
        ChatHouseholdEmojiImage(
          name: 'broken',
          image: MemoryImage(Uint8List(1)),
          size: 48,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkAddEmojiDialog',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        QuarkAddEmojiDialog(
          onPickImage: () => log('QuarkAddEmojiDialog.onPickImage'),
          onSubmit: (name) => log('QuarkAddEmojiDialog.onSubmit($name)'),
          onCancel: () => log('QuarkAddEmojiDialog.onCancel'),
        ),
        QuarkAddEmojiDialog(
          image: galleryHouseholdEmoji['our-dog'],
          validator: (name) => galleryHouseholdEmoji.containsKey(name)
              ? 'There is already an emoji with that name.'
              : null,
          error: 'This Quark already has 200 emoji.',
          onPickImage: () => log('QuarkAddEmojiDialog.onPickImage'),
          onSubmit: (name) => log('QuarkAddEmojiDialog.onSubmit($name)'),
          onCancel: () => log('QuarkAddEmojiDialog.onCancel'),
        ),
        QuarkAddEmojiDialog(
          image: galleryHouseholdEmoji['our-dog'],
          isSubmitting: true,
          onPickImage: () => log('QuarkAddEmojiDialog.onPickImage'),
          onSubmit: (name) => log('QuarkAddEmojiDialog.onSubmit($name)'),
          onCancel: () => log('QuarkAddEmojiDialog.onCancel'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ChatStickerImage',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 16,
      runSpacing: 16,
      children: [
        for (final id in ['waving-cat', 'thumbs-up-dog', 'birthday-cake'])
          ChatStickerImage(sticker: ChatStickers.find('quark', id)!),
        // A sticker a newer app sent that this one lacks.
        const ChatStickerImage(
          sticker: ChatStickerItem(
            pack: 'quark',
            id: 'dancing-llama',
            name: 'dancing llama',
          ),
        ),
        ChatStickerImage(
          sticker: ChatStickers.find('quark', 'good-night')!,
          size: 36,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkEmojiSuggestions',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 280,
          child: QuarkEmojiSuggestions(
            suggestions: const [
              (shortcode: 'tada', emoji: '🎉', name: 'party popper'),
              (shortcode: 'thumbsup', emoji: '👍', name: 'thumbs up'),
              (shortcode: 'heart', emoji: '❤️', name: 'red heart'),
              (shortcode: 'our-dog', emoji: ':our-dog:', name: 'our-dog'),
            ],
            householdEmoji: galleryHouseholdEmoji,
            highlighted: 'thumbsup',
            onSelect: (suggestion) =>
                log('QuarkEmojiSuggestions.onSelect(${suggestion.shortcode})'),
          ),
        ),
        SizedBox(
          width: 280,
          child: QuarkEmojiSuggestions(
            suggestions: const [(shortcode: 'fire', emoji: '🔥', name: 'fire')],
            onSelect: (suggestion) =>
                log('QuarkEmojiSuggestions.onSelect(${suggestion.shortcode})'),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkMentionSuggestions',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 280,
          child: QuarkMentionSuggestions(
            names: const ['ada', 'adam', 'adele'],
            highlighted: 'adam',
            onSelect: (name) => log('QuarkMentionSuggestions.onSelect($name)'),
          ),
        ),
        SizedBox(
          width: 280,
          child: QuarkMentionSuggestions(
            names: const ['bob', 'cy'],
            // A nickname, with the username beside it (#5386).
            labels: const {'bob': 'Bobby Lee'},
            onSelect: (name) => log('QuarkMentionSuggestions.onSelect($name)'),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkComposerContextBar',
    group: 'Chat',
    build: (context, log) => SizedBox(
      width: 360,
      child: QuarkComposerContextBar(
        icon: QuarkIcons.edit_outlined,
        title: 'Editing message',
        text: 'Dinner at 7, and :our-dog: is coming',
        householdEmoji: galleryHouseholdEmoji,
        onCancel: () => log('QuarkComposerContextBar.onCancel'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkPresenceBadge',
    group: 'Chat',
    build: (context, log) => const Wrap(
      spacing: 24,
      children: [
        // An online account's avatar, and a direct message's person.
        QuarkPresenceBadge(
          child: QuarkAvatar(id: 'ada', name: 'Ada', size: 28),
        ),
        QuarkPresenceBadge(
          dotSize: 8,
          child: Icon(QuarkIcons.person_outline, size: 18),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkLinkPreviewCard',
    group: 'Chat',
    build: (context, log) => SizedBox(
      width: 360,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          QuarkLinkPreviewCard(
            id: 'demo',
            preview: ChatLinkPreviewItem(
              url: Uri.parse('https://news.example.com/2026/12/story'),
              title: 'City council approves the new riverside park',
              siteName: 'Example News',
              description:
                  'Work starts in spring, with the first paths open '
                  'by the end of summer.',
            ),
            onOpen: () => log('QuarkLinkPreviewCard.onOpen'),
          ),
          const SizedBox(height: 12),
          QuarkLinkPreviewCard(
            id: 'composer',
            preview: ChatLinkPreviewItem(
              url: Uri.parse('https://www.example.com/'),
              title:
                  'A page whose title goes on far longer than any card '
                  'should ever have to hold, so it is cut at two lines',
            ),
            onRemove: () => log('QuarkLinkPreviewCard.onRemove'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkTypingIndicator',
    group: 'Chat',
    build: (context, log) => const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        QuarkTypingIndicator(names: ['ada']),
        QuarkTypingIndicator(names: ['ada', 'bob']),
        QuarkTypingIndicator(names: ['ada', 'bob', 'carol']),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkMemberList',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 280,
          height: 360,
          child: QuarkMemberList(
            members: galleryChatMembers,
            permissions: ChatPermissionPreset.moderator.permissions,
            expandedIds: const {'family'},
            onToggleExpanded: (id) =>
                log('QuarkMemberList.onToggleExpanded($id)'),
            onAddMembers: () => log('QuarkMemberList.onAddMembers'),
            onRemove: (id) => log('QuarkMemberList.onRemove($id)'),
            onMessage: (id) => log('QuarkMemberList.onMessage($id)'),
          ),
        ),
        SizedBox(
          width: 280,
          height: 360,
          child: QuarkMemberList(
            members: galleryChatMembers,
            permissions: ChatPermissionPreset.viewer.permissions,
            onToggleExpanded: (id) =>
                log('QuarkMemberList.onToggleExpanded($id)'),
            onAddMembers: () => log('QuarkMemberList.onAddMembers'),
            onRemove: (id) => log('QuarkMemberList.onRemove($id)'),
          ),
        ),
        // An account with a nickname, as an admin sees it (#5386): its
        // username and label under it, and a menu that clears either. The
        // reader's own row has a menu for their label.
        SizedBox(
          width: 280,
          height: 200,
          child: QuarkMemberList(
            members: const [
              ChatMemberItem(id: '7', name: 'ada'),
              ChatMemberItem(
                id: '8',
                name: 'Bobby Lee',
                accountName: 'bob',
                label: 'Treasurer',
              ),
            ],
            permissions: ChatPermissionPreset.moderator.permissions,
            selfId: '7',
            onEditNickname: () => log('QuarkMemberList.onEditNickname'),
            onEditLabel: () => log('QuarkMemberList.onEditLabel'),
            onClearLabel: (id) => log('QuarkMemberList.onClearLabel($id)'),
            onRemove: (id) => log('QuarkMemberList.onRemove($id)'),
            onClearNickname: (id) =>
                log('QuarkMemberList.onClearNickname($id)'),
          ),
        ),
        // An anonymous channel as a member manager sees it: aliases, with
        // the account behind each and a button to rename it.
        SizedBox(
          width: 280,
          height: 360,
          child: QuarkMemberList(
            members: const [
              ChatMemberItem(
                id: '7',
                name: 'Anonymous 4821',
                accountName: 'ada',
                permissions: {ChatPermission.manageMembers},
              ),
              ChatMemberItem(
                id: '8',
                name: 'Fox',
                accountName: 'bob',
                permissions: {ChatPermission.readMessages},
              ),
            ],
            permissions: ChatPermissionPreset.moderator.permissions,
            onRemove: (id) => log('QuarkMemberList.onRemove($id)'),
            onEditAlias: (id) => log('QuarkMemberList.onEditAlias($id)'),
          ),
        ),
        // Identity verification states (#2748): verified, unverified, changed.
        SizedBox(
          width: 280,
          height: 360,
          child: QuarkMemberList(
            members: const [
              ChatMemberItem(
                id: 'ada',
                name: 'Ada',
                permissions: {ChatPermission.readMessages},
              ),
              ChatMemberItem(
                id: 'bob',
                name: 'Bob',
                trustStatus: ChatMemberTrustStatus.verified,
                permissions: {ChatPermission.readMessages},
              ),
              ChatMemberItem(
                id: 'carol',
                name: 'Carol',
                trustStatus: ChatMemberTrustStatus.unverified,
                permissions: {ChatPermission.readMessages},
              ),
              ChatMemberItem(
                id: 'dave',
                name: 'Dave',
                trustStatus: ChatMemberTrustStatus.changed,
                permissions: {ChatPermission.readMessages},
              ),
            ],
            selfId: 'ada',
            onVerifyMember: (id) => log('QuarkMemberList.onVerifyMember($id)'),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkChatPermissionPicker',
    group: 'Chat',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 360,
          child: QuarkChatPermissionPicker(
            keyPrefix: 'gallery_member',
            permissions: ChatPermissionPreset.member.permissions,
            onChanged: (set) => log(
              'QuarkChatPermissionPicker.onChanged(${ChatPermissionPreset.labelOf(set)})',
            ),
          ),
        ),
        SizedBox(
          width: 360,
          child: QuarkChatPermissionPicker(
            keyPrefix: 'gallery_custom',
            permissions: const {ChatPermission.manageMembers},
            heldPermissions: ChatPermissionPreset.moderator.permissions,
            onChanged: (set) => log(
              'QuarkChatPermissionPicker.onChanged(${ChatPermissionPreset.labelOf(set)})',
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkChatAdminPanel',
    group: 'Chat',
    build: (context, log) {
      const summary = ChatAdminSummaryData(
        channelCount: 3,
        totalMessages: 142,
        formattedStorage: '18.4 MB',
        channelsNeedingAttention: 2,
      );
      const channels = [
        ChatAdminChannelHealthItem(
          id: '1',
          name: 'general',
          isDefault: true,
          memberCount: 4,
          messageCount: 96,
          formattedStorage: '12.1 MB',
          latestKeyVersion: 2,
          membersWithLatestKey: 4,
        ),
        ChatAdminChannelHealthItem(
          id: '2',
          name: 'family-budget',
          isPrivate: true,
          memberCount: 3,
          messageCount: 34,
          formattedStorage: '5.8 MB',
          latestKeyVersion: 1,
          membersWithLatestKey: 2,
          membersMissingLatestKey: 1,
          waitingForKeyHolder: true,
        ),
        ChatAdminChannelHealthItem(
          id: '3',
          name: 'old-trip',
          isPrivate: true,
          memberCount: 2,
          ownerCount: 0,
          messageCount: 12,
          formattedStorage: '512 KB',
          latestKeyVersion: 1,
          membersWithLatestKey: 2,
          needsOwner: true,
        ),
      ];
      const activity = [
        ChatAdminActivityItem(
          id: '101',
          channelName: 'old-trip',
          summary: 'Transferred ownership to carol',
          timestampLabel: '10m ago',
          verified: false,
        ),
        ChatAdminActivityItem(
          id: '100',
          channelName: 'family-budget',
          summary: 'ada created key v1',
          timestampLabel: 'Yesterday',
        ),
      ];
      const members = [
        ChatAdminMemberItem(
          userId: '1',
          username: 'ada',
          directChannelCount: 2,
        ),
        ChatAdminMemberItem(
          userId: '2',
          username: 'carol',
          directChannelCount: 1,
        ),
      ];
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          for (final tab in ChatAdminTab.values)
            SizedBox(
              width: 380,
              child: QuarkChatAdminPanel(
                summary: summary,
                channels: channels,
                activity: activity,
                members: members,
                selectedTab: tab,
                onSelectTab: (next) =>
                    log('QuarkChatAdminPanel.onSelectTab(${next.name})'),
                onTransferOwnership: (ch) =>
                    log('QuarkChatAdminPanel.onTransferOwnership(${ch.id})'),
                onRemoveMemberFromChannels: (m) => log(
                  'QuarkChatAdminPanel.onRemoveMemberFromChannels(${m.userId})',
                ),
                hasMoreActivity: true,
                onLoadMoreActivity: () =>
                    log('QuarkChatAdminPanel.onLoadMoreActivity()'),
              ),
            ),
        ],
      );
    },
  ),

  GalleryEntry(
    name: 'DiscoveredQuarkList',
    group: 'Settings',
    build: (context, log) => DiscoveredQuarkList(
      quarks: const [
        HostItem(name: 'Quark on quark', address: 'https://quark.local'),
        HostItem(name: 'Quark on quark-2', address: 'https://quark-2.local'),
      ],
      isLoading: true,
      onSelect: (quark) =>
          log('DiscoveredQuarkList.onSelect(${quark.address})'),
    ),
  ),
  GalleryEntry(
    name: 'ComputerBackupPanel',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: ComputerBackupPanel(
        enabled: true,
        onEnabledChanged: (on) =>
            log('ComputerBackupPanel.onEnabledChanged($on)'),
        folders: const [
          ComputerBackupFolderItem(
            id: '/home/ada/Documents',
            name: 'Documents',
            path: '/home/ada/Documents',
          ),
          ComputerBackupFolderItem(
            id: '/media/ada/Photos',
            name: 'Photos',
            path: '/media/ada/Photos',
            note:
                "This folder can't be found. If it is on a drive, plug the "
                'drive in. The copies on your Quark are safe.',
          ),
          ComputerBackupFolderItem(
            id: '/Users/ada/Downloads',
            name: 'Downloads',
            path: '/Users/ada/Downloads',
            note:
                "Quark isn't allowed to open this folder. The copies on your "
                'Quark are safe.',
            canChooseAgain: true,
          ),
        ],
        onRemoveFolder: (id) => log('ComputerBackupPanel.onRemoveFolder($id)'),
        onChooseFolderAgain: (id) =>
            log('ComputerBackupPanel.onChooseFolderAgain($id)'),
        shortcuts: const {'downloads': 'Downloads'},
        onAddFolder: (id) => log('ComputerBackupPanel.onAddFolder($id)'),
        computerName: 'Ada-Laptop',
        onRename: () => log('ComputerBackupPanel.onRename'),
        deviceName: 'Built-in storage',
        onChooseDevice: () => log('ComputerBackupPanel.onChooseDevice'),
        summary: const BackupStatusDeviceItem(
          id: 'this_computer',
          name: 'Ada-Laptop',
          isThisDevice: true,
          headline: "2 couldn't be backed up",
          detail: '1,198 files are on your Quark.',
          tone: BackupStatusTone.error,
          facts: [
            'Last backed up 2 hours ago',
            '3 folders of files that apps can make again skipped.',
          ],
          canRetryAll: true,
        ),
        onRetryAll: () => log('ComputerBackupPanel.onRetryAll'),
        skipped: const [
          '1 file changed a short while ago and will be copied by itself.',
        ],
        onShowSkipped: () => log('ComputerBackupPanel.onShowSkipped'),
        onShowDeleted: () => log('ComputerBackupPanel.onShowDeleted'),
        onBackUpNow: () => log('ComputerBackupPanel.onBackUpNow'),
        keepsRunning: true,
        onKeepsRunningChanged: (on) =>
            log('ComputerBackupPanel.onKeepsRunningChanged($on)'),
        onQuit: () => log('ComputerBackupPanel.onQuit'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'ComputerBackupPanel (first copy)',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: ComputerBackupPanel(
        enabled: true,
        onEnabledChanged: (on) =>
            log('ComputerBackupPanel.onEnabledChanged($on)'),
        folders: const [
          ComputerBackupFolderItem(
            id: '/home/ada/Documents',
            name: 'Documents',
            path: '/home/ada/Documents',
          ),
          ComputerBackupFolderItem(
            id: '/media/ada/Photos',
            name: 'Photos',
            path: '/media/ada/Photos',
            note:
                "This folder can't be found. If it is on a drive, plug the "
                'drive in. The copies on your Quark are safe.',
          ),
        ],
        onRemoveFolder: (id) => log('ComputerBackupPanel.onRemoveFolder($id)'),
        shortcuts: const {'downloads': 'Downloads'},
        onAddFolder: (id) => log('ComputerBackupPanel.onAddFolder($id)'),
        computerName: 'Ada-Laptop',
        onRename: () => log('ComputerBackupPanel.onRename'),
        deviceName: 'Built-in storage',
        onChooseDevice: () => log('ComputerBackupPanel.onChooseDevice'),
        question: const ComputerBackupQuestion(
          message: '12,400 files, 38 GB. Your Quark has 410 GB free.',
          acceptLabel: 'Start copying',
          declineLabel: 'Not now',
        ),
        onAnswer: (yes) => log('ComputerBackupPanel.onAnswer($yes)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'ComputerBackupPanel (running)',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: ComputerBackupPanel(
        enabled: true,
        onEnabledChanged: (on) =>
            log('ComputerBackupPanel.onEnabledChanged($on)'),
        folders: const [
          ComputerBackupFolderItem(
            id: '/home/ada/Documents',
            name: 'Documents',
            path: '/home/ada/Documents',
          ),
          ComputerBackupFolderItem(
            id: '/media/ada/Photos',
            name: 'Photos',
            path: '/media/ada/Photos',
            note:
                "This folder can't be found. If it is on a drive, plug the "
                'drive in. The copies on your Quark are safe.',
          ),
        ],
        onRemoveFolder: (id) => log('ComputerBackupPanel.onRemoveFolder($id)'),
        shortcuts: const {'downloads': 'Downloads'},
        onAddFolder: (id) => log('ComputerBackupPanel.onAddFolder($id)'),
        computerName: 'Ada-Laptop',
        onRename: () => log('ComputerBackupPanel.onRename'),
        deviceName: 'Built-in storage',
        onChooseDevice: () => log('ComputerBackupPanel.onChooseDevice'),
        status: 'Backing up. 310 of 1,200 files done.',
        isBusy: true,
        progress: 0.26,
        onStop: () => log('ComputerBackupPanel.onStop'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'ComputerBackupSkippedDialog',
    group: 'Settings',
    build: (context, log) => ComputerBackupSkippedDialog(
      items: const [
        ComputerBackupSkippedItem(
          path: '/home/ada/Downloads/holiday.iso',
          reason: 'Too large to back up',
        ),
        ComputerBackupSkippedItem(
          path: '/home/ada/Documents/taxes.pdf',
          reason: "Quark couldn't open it. It will try again next time.",
        ),
      ],
      total: 12,
      onRetry: () => log('ComputerBackupSkippedDialog.onRetry'),
      onClose: () => log('ComputerBackupSkippedDialog.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'ComputerBackupSkippedDialog (deleted on the Quark)',
    group: 'Settings',
    build: (context, log) => ComputerBackupSkippedDialog(
      title: 'Deleted on your Quark',
      items: const [
        ComputerBackupSkippedItem(
          path: '/home/ada/Documents/old-letter.odt',
          reason:
              'Its copy was deleted on your Quark. The file on this computer '
              'is still here.',
        ),
      ],
      total: 1,
      retryItemLabel: 'Back up again',
      onRetryItem: (path) =>
          log('ComputerBackupSkippedDialog.onRetryItem($path)'),
      onClose: () => log('ComputerBackupSkippedDialog.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'ConnectDevicePanel',
    group: 'Settings',
    build: (context, log) => ConnectDevicePanel(
      info: const ConnectDeviceInfo(
        address: 'https://quark.local',
        fingerprint: 'ABCD-EFGH-IJKL-MNOP',
        pairingLink: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
        appLink: 'quark://app/connect?h=quark.local&id=ABCD-EFGH-IJKL-MNOP',
      ),
      onRetry: () => log('ConnectDevicePanel.onRetry'),
      onCopy: (text) async => log('ConnectDevicePanel.onCopy($text)'),
      onGetApp: () => log('ConnectDevicePanel.onGetApp'),
    ),
  ),
  GalleryEntry(
    name: 'ConnectPhonePanel',
    group: 'Settings',
    build: (context, log) => ConnectPhonePanel(
      link:
          'quark://app/add-quark?v=1&n=quark&h=quark.local&h=192.168.1.20'
          '&c=0123456789abcdef0123456789abcdef',
      remaining: const Duration(seconds: 95),
      onNewCode: () => log('ConnectPhonePanel.onNewCode'),
      onInstallWithObtainium: () =>
          log('ConnectPhonePanel.onInstallWithObtainium'),
      onDownloadAndroidApk: () => log('ConnectPhonePanel.onDownloadAndroidApk'),
    ),
  ),
  GalleryEntry(
    name: 'OpdsSetupSectionCard',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: OpdsSetupSectionCard(
        devices: const [
          OpdsDeviceItem(
            id: '1',
            label: 'Kindle Paperwhite',
            prefix: 'K7M9',
            createdLabel: '2 days ago',
            lastUsedLabel: 'Last used 5m ago',
          ),
          OpdsDeviceItem(
            id: '2',
            label: 'Kobo Clara',
            prefix: 'R3WT',
            createdLabel: '1 week ago',
            lastUsedLabel: 'Never used',
          ),
        ],
        onAddDevice: () => log('OpdsSetupSectionCard.onAddDevice'),
        onRemoveDevice: (id) => log('OpdsSetupSectionCard.onRemoveDevice($id)'),
        onShowGuides: () => log('OpdsSetupSectionCard.onShowGuides'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'OpdsSetupSectionCard (music apps)',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: OpdsSetupSectionCard(
        copy: DeviceAppCopy.musicApps,
        devices: const [
          OpdsDeviceItem(
            id: '1',
            label: 'My phone',
            prefix: 'K7M9',
            createdLabel: '2 days ago',
            lastUsedLabel: 'Last used 5m ago',
          ),
        ],
        onAddDevice: () => log('OpdsSetupSectionCard.onAddDevice'),
        onRemoveDevice: (id) => log('OpdsSetupSectionCard.onRemoveDevice($id)'),
        onShowGuides: () => log('OpdsSetupSectionCard.onShowGuides'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'OpdsSetupSectionCard (network drive)',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: OpdsSetupSectionCard(
        copy: DeviceAppCopy.networkDrive,
        devices: const [
          OpdsDeviceItem(
            id: '1',
            label: 'Living room Mac',
            prefix: 'K7M9',
            createdLabel: '2 days ago',
            lastUsedLabel: 'Last used 5m ago',
            accessLabel: 'Can view and change files',
          ),
          OpdsDeviceItem(
            id: '2',
            label: 'Work laptop',
            prefix: 'R3WT',
            createdLabel: '1 week ago',
            lastUsedLabel: 'Never used',
            accessLabel: 'View only',
          ),
        ],
        onAddDevice: () => log('OpdsSetupSectionCard.onAddDevice'),
        onRemoveDevice: (id) => log('OpdsSetupSectionCard.onRemoveDevice($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'OpdsSetupCreateDialog',
    group: 'Settings',
    build: (context, log) => OpdsSetupCreateDialog(
      onSubmit: (label, _) => log('OpdsSetupCreateDialog.onSubmit($label)'),
      onCancel: () => log('OpdsSetupCreateDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'OpdsSetupCreateDialog (network drive)',
    group: 'Settings',
    build: (context, log) => OpdsSetupCreateDialog(
      copy: DeviceAppCopy.networkDrive,
      accessOptions: const [
        DeviceAccessOption(
          id: 'dav:read-write',
          label: 'Can view and change files',
        ),
        DeviceAccessOption(id: 'dav:read', label: 'View only'),
      ],
      selectedAccess: 'dav:read-write',
      onAccessChanged: (id) =>
          log('OpdsSetupCreateDialog.onAccessChanged($id)'),
      onSubmit: (label, _) => log('OpdsSetupCreateDialog.onSubmit($label)'),
      onCancel: () => log('OpdsSetupCreateDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'NetworkDriveSwitchCard',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: NetworkDriveSwitchCard(
        enabled: false,
        onChanged: (on) => log('NetworkDriveSwitchCard.onChanged($on)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'NetworkDriveSwitchCard (member)',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: const NetworkDriveSwitchCard(enabled: true),
    ),
  ),
  GalleryEntry(
    name: 'OpdsSetupRevealDialog',
    group: 'Settings',
    build: (context, log) => OpdsSetupRevealDialog(
      credential: const OpdsCreatedCredential(
        label: 'Kindle Paperwhite',
        password: 'K7M9-P2XQ-4VN8-R3WT-6BHY',
        username: 'alice',
        addresses: [
          OpdsAddressItem(
            kind: 'local',
            label: 'Home Wi-Fi',
            url: 'https://quark.local/opds',
          ),
          OpdsAddressItem(
            kind: 'lan',
            label: 'Home Wi-Fi (IP address)',
            url: 'https://192.168.1.42/opds',
          ),
          OpdsAddressItem(
            kind: 'remote',
            label: 'Remote access',
            url: 'https://quark.tailnet.ts.net/opds',
          ),
        ],
        guides: [
          OpdsGuideItem(
            client: 'KOReader',
            steps:
                'Open the top menu, choose Search, then OPDS catalog, tap +, '
                'and enter Quark with the catalog address, username, and '
                'reading app password.',
          ),
          OpdsGuideItem(
            client: 'Moon+ Reader',
            steps:
                'Open Net Library, tap Add new catalog, enter the catalog '
                'address, username, and password, and turn on Trust '
                'self-signed SSL on home Wi-Fi.',
          ),
          OpdsGuideItem(
            client: 'Kobo',
            steps:
                'Install KOReader on your Kobo, then add Quark under Search '
                '-> OPDS catalog.',
          ),
        ],
        tlsNote:
            'KOReader and Moon+ Reader work with Quark\'s home certificate '
            'right away.',
      ),
      onCopyAddress: (value) async =>
          log('OpdsSetupRevealDialog.onCopyAddress($value)'),
      onCopyUsername: (value) async =>
          log('OpdsSetupRevealDialog.onCopyUsername($value)'),
      onCopyPassword: (value) async =>
          log('OpdsSetupRevealDialog.onCopyPassword($value)'),
      onDone: () => log('OpdsSetupRevealDialog.onDone'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkTotpSetupDialog',
    group: 'Settings',
    build: (context, log) => QuarkTotpSetupDialog(
      otpauthUri:
          'otpauth://totp/Quark:alice?secret=JBSWY3DPEHPK3PXP'
          '&issuer=Quark&algorithm=SHA1&digits=6&period=30',
      secret: 'JBSWY3DPEHPK3PXP',
      onCopySecret: (value) async =>
          log('QuarkTotpSetupDialog.onCopySecret($value)'),
      onVerify: (code) => log('QuarkTotpSetupDialog.onVerify($code)'),
      onCancel: () => log('QuarkTotpSetupDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkTotpChallengeCard',
    group: 'Settings',
    build: (context, log) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400),
      child: QuarkTotpChallengeCard(
        username: 'alice',
        onSubmit: (code) => log('QuarkTotpChallengeCard.onSubmit($code)'),
        onBack: () => log('QuarkTotpChallengeCard.onBack'),
        onRecover: () => log('QuarkTotpChallengeCard.onRecover'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'ConnectPhonePanel (expired)',
    group: 'Settings',
    build: (context, log) => ConnectPhonePanel(
      link: 'quark://app/add-quark?v=1&h=quark.local',
      remaining: Duration.zero,
      onNewCode: () => log('ConnectPhonePanel.onNewCode'),
    ),
  ),
  GalleryEntry(
    name: 'ConnectQuarkStatus',
    group: 'Settings',
    build: (context, log) => ConnectQuarkStatus(
      step: ConnectQuarkStep.connecting,
      quarkName: 'quark',
      onSignIn: () => log('ConnectQuarkStatus.onSignIn'),
      onClose: () => log('ConnectQuarkStatus.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'ConnectQuarkStatus (sign in)',
    group: 'Settings',
    build: (context, log) => ConnectQuarkStatus(
      step: ConnectQuarkStep.signIn,
      quarkName: 'quark',
      error:
          'That code has run out. Sign in with your password, or show a new '
          'code on your computer and scan it again.',
      onSignIn: () => log('ConnectQuarkStatus.onSignIn'),
      onClose: () => log('ConnectQuarkStatus.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'DisplaySignInPrompt',
    group: 'Settings',
    build: (context, log) => DisplaySignInPrompt(
      status: DisplaySignInStatus.ready,
      onApprove: () => log('DisplaySignInPrompt.onApprove'),
      onCancel: () => log('DisplaySignInPrompt.onCancel'),
      onDone: () => log('DisplaySignInPrompt.onDone'),
    ),
  ),
  GalleryEntry(
    name: 'DisplaySignInPrompt (unlock)',
    group: 'Settings',
    build: (context, log) => DisplaySignInPrompt(
      status: DisplaySignInStatus.ready,
      unlock: true,
      onApprove: () => log('DisplaySignInPrompt.onApprove'),
      onCancel: () => log('DisplaySignInPrompt.onCancel'),
      onDone: () => log('DisplaySignInPrompt.onDone'),
    ),
  ),
  GalleryEntry(
    name: 'DownloadPrivacySetting',
    group: 'Settings',
    build: (context, log) => DownloadPrivacySetting(
      removeLocation: true,
      removeCamera: false,
      onRemoveLocationChanged: (on) =>
          log('DownloadPrivacySetting.onRemoveLocationChanged($on)'),
      onRemoveCameraChanged: (on) =>
          log('DownloadPrivacySetting.onRemoveCameraChanged($on)'),
    ),
  ),
  GalleryEntry(
    name: 'ReplayGainSetting',
    group: 'Settings',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReplayGainSetting(
          mode: ReplayGainMode.auto,
          onChanged: (mode) => log('ReplayGainSetting.onChanged(${mode.name})'),
        ),
        // Disabled, as when nothing can be saved.
        const ReplayGainSetting(mode: ReplayGainMode.off),
      ],
    ),
  ),
  GalleryEntry(
    name: 'MusicEqualizerSetting',
    group: 'Settings',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // A native build: more bass, no limiter, quieter to make room.
        MusicEqualizerSetting(
          settings: EqualizerSettings(
            enabled: true,
            gainsDb: EqualizerPreset.moreBass.gainsDb,
          ),
          onChanged: (eq) => log('MusicEqualizerSetting.onChanged($eq)'),
        ),
        // The web, with its limiter.
        MusicEqualizerSetting(
          settings: EqualizerSettings(enabled: true, preampDb: -3),
          hasLimiter: true,
          onChanged: (eq) => log('MusicEqualizerSetting.onChanged($eq)'),
        ),
        // Off: only the switch.
        MusicEqualizerSetting(
          settings: EqualizerSettings.off,
          onChanged: (eq) => log('MusicEqualizerSetting.onChanged($eq)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhotoMapSetting',
    group: 'Settings',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PhotoMapSetting(
          enabled: true,
          tiles: PhotoMapTileSource.quark,
          openStreetMapAllowed: false,
          onEnabledChanged: (on) =>
              log('PhotoMapSetting.onEnabledChanged($on)'),
          onTilesChanged: (source) =>
              log('PhotoMapSetting.onTilesChanged(${source.name})'),
          onCustomTileUrlSaved: (url) =>
              log('PhotoMapSetting.onCustomTileUrlSaved($url)'),
        ),
        // An admin, with a household tile server chosen.
        PhotoMapSetting(
          enabled: true,
          tiles: PhotoMapTileSource.custom,
          customTileUrl: 'https://tiles.example/{z}/{x}/{y}.png',
          onEnabledChanged: (on) =>
              log('PhotoMapSetting.onEnabledChanged($on)'),
          onTilesChanged: (source) =>
              log('PhotoMapSetting.onTilesChanged(${source.name})'),
          onCustomTileUrlSaved: (url) =>
              log('PhotoMapSetting.onCustomTileUrlSaved($url)'),
          onDefaultEnabledChanged: (on) =>
              log('PhotoMapSetting.onDefaultEnabledChanged($on)'),
          onOpenStreetMapAllowedChanged: (on) =>
              log('PhotoMapSetting.onOpenStreetMapAllowedChanged($on)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkSettingsHub',
    group: 'Settings',
    build: (context, log) => SizedBox(
      height: 520,
      child: QuarkSettingsHub(
        title: 'Settings',
        header: QuarkSettingsSummaryCard(
          username: 'ada',
          subtitle: 'Admin · Home',
          healthLabel: 'Your Quark is working well',
          healthTone: SettingsHealthTone.good,
          onTapProfile: () => log('QuarkSettingsSummaryCard.onTapProfile'),
          onTapHealth: () => log('QuarkSettingsSummaryCard.onTapHealth'),
        ),
        searchQuery: '',
        onSearchChanged: (q) => log('QuarkSettingsHub.onSearchChanged($q)'),
        groups: const [
          SettingsHubGroup(
            title: 'For you',
            items: [
              SettingsHubItem(
                id: 'appearance',
                icon: QuarkIcons.palette_outlined,
                title: 'Appearance',
                description: 'Dark · Classic',
                settings: ['Theme', 'High contrast', 'Left-handed mode'],
              ),
              SettingsHubItem(
                id: 'device',
                icon: QuarkIcons.devices,
                title: 'This device',
                description: 'Home',
                settings: ['Backend hosts', 'Phone backup', 'Demo mode'],
              ),
              SettingsHubItem(
                id: 'account',
                icon: QuarkIcons.person_outline,
                title: 'Account',
                description: 'Signed in as ada',
                settings: ['Change password', 'Recovery phrase'],
              ),
            ],
          ),
          SettingsHubGroup(
            title: 'This Quark',
            note: 'Changes here apply to the whole household.',
            items: [
              SettingsHubItem(
                id: 'people',
                icon: QuarkIcons.group_outlined,
                title: 'People',
                description: '1 request waiting',
                badgeCount: 1,
                badgeLabel: '1 request waiting',
                settings: ['Requests', 'People', 'Groups'],
              ),
              SettingsHubItem(
                id: 'health',
                icon: QuarkIcons.monitor_heart_outlined,
                title: 'Health',
                description: 'Working well',
                settings: ['CPU', 'Memory', 'Disk'],
              ),
            ],
          ),
        ],
        selectedId: 'account',
        onSelect: (id) => log('QuarkSettingsHub.onSelect($id)'),
        onBack: () => log('QuarkSettingsHub.onBack'),
        contentBuilder: (context, id) => Center(child: Text('The $id section')),
      ),
    ),
  ),
  GalleryEntry(
    name: 'QuarkSettingsSummaryCard',
    group: 'Settings',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkSettingsSummaryCard(
          username: 'ada',
          subtitle: 'Admin · Home',
          healthLabel: 'Your Quark is working well',
          healthTone: SettingsHealthTone.good,
          onTapProfile: () => log('QuarkSettingsSummaryCard.onTapProfile'),
          onTapHealth: () => log('QuarkSettingsSummaryCard.onTapHealth'),
        ),
        const SizedBox(height: 16),
        QuarkSettingsSummaryCard(
          username: 'bob',
          subtitle: 'Member · Home',
          healthLabel: '1 health alert',
          healthTone: SettingsHealthTone.warning,
          onTapProfile: () => log('QuarkSettingsSummaryCard(bob).onTapProfile'),
        ),
        const SizedBox(height: 16),
        const QuarkSettingsSummaryCard(
          username: 'ada',
          subtitle: 'Home',
          healthLabel: "Can't reach your Quark",
          healthTone: SettingsHealthTone.error,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'LookBackSetting',
    group: 'Settings',
    build: (context, log) => LookBackSetting(
      enabled: true,
      onChanged: (on) => log('LookBackSetting.onChanged($on)'),
    ),
  ),
  GalleryEntry(
    name: 'LyricsLookupSetting',
    group: 'Settings',
    build: (context, log) => LyricsLookupSetting(
      enabled: false,
      service: 'LRCLIB',
      host: 'lrclib.net',
      onChanged: (on) => log('LyricsLookupSetting.onChanged($on)'),
    ),
  ),
  GalleryEntry(
    name: 'NewEventReminderSetting',
    group: 'Settings',
    build: (context, log) => NewEventReminderSetting(
      timed: 60,
      allDay: null,
      onTimedChanged: (minutes) =>
          log('NewEventReminderSetting.onTimedChanged($minutes)'),
      onAllDayChanged: (minutes) =>
          log('NewEventReminderSetting.onAllDayChanged($minutes)'),
    ),
  ),
  GalleryEntry(
    name: 'MorningSummarySetting',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        MorningSummarySetting(
          enabled: true,
          timeLabel: '7:30 AM',
          onChanged: (on) => log('MorningSummarySetting.onChanged($on)'),
          onPickTime: () => log('MorningSummarySetting.onPickTime'),
        ),
        MorningSummarySetting(
          enabled: false,
          timeLabel: '7:30 AM',
          onChanged: (on) => log('MorningSummarySetting.onChanged($on)'),
          note:
              "Alerts are off for Quark on this phone. To get the summary, "
              "open the phone's Settings, find Quark, and allow notifications.",
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'BackupReminderSetting',
    group: 'Settings',
    build: (context, log) => BackupReminderSetting(
      enabled: true,
      onChanged: (on) => log('BackupReminderSetting.onChanged($on)'),
    ),
  ),
  GalleryEntry(
    name: 'CalendarAlertsSetting',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        CalendarAlertsSetting(
          enabled: true,
          onChanged: (on) => log('CalendarAlertsSetting.onChanged($on)'),
        ),
        CalendarAlertsSetting(
          enabled: true,
          blocked: true,
          onChanged: (on) => log('CalendarAlertsSetting.onChanged($on)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'PhoneAlertsPermissionBanner',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        PhoneAlertsPermissionBanner(
          blocked: false,
          onAllow: () => log('PhoneAlertsPermissionBanner.onAllow'),
        ),
        const SizedBox(height: 12),
        const PhoneAlertsPermissionBanner(blocked: true),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ChatAlertsSetting',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        ChatAlertsSetting(
          doNotDisturb: false,
          onDoNotDisturbChanged: (on) =>
              log('ChatAlertsSetting.onDoNotDisturbChanged($on)'),
        ),
        ChatAlertsSetting(
          doNotDisturb: false,
          hideNames: true,
          onHideNamesChanged: (on) =>
              log('ChatAlertsSetting.onHideNamesChanged($on)'),
          showPhoneAlerts: false,
          onDoNotDisturbChanged: (on) =>
              log('ChatAlertsSetting.onDoNotDisturbChanged($on)'),
        ),
        ChatAlertsSetting(
          doNotDisturb: false,
          onAllow: () => log('ChatAlertsSetting.onAllow'),
          onDoNotDisturbChanged: (on) =>
              log('ChatAlertsSetting.onDoNotDisturbChanged($on)'),
        ),
        ChatAlertsSetting(
          doNotDisturb: true,
          blocked: true,
          error: "Couldn't save your settings.",
          onDoNotDisturbChanged: (on) =>
              log('ChatAlertsSetting.onDoNotDisturbChanged($on)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'RemindEveryoneSetting',
    group: 'Settings',
    build: (context, log) => RemindEveryoneSetting(
      enabled: false,
      onChanged: (on) => log('RemindEveryoneSetting.onChanged($on)'),
    ),
  ),
  GalleryEntry(
    name: 'FeatureFlagTile',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        FeatureFlagTile(
          flagKey: 'chat',
          label: 'Chat',
          description:
              'Messages between people on this Quark. Off hides the '
              'feature; stored data is kept.',
          enabled: true,
          onChanged: (on) => log('FeatureFlagTile.onChanged(chat, $on)'),
        ),
        FeatureFlagTile(
          flagKey: 'notes',
          label: 'Notes',
          description: 'Saving a change: the switch holds still.',
          enabled: false,
          isBusy: true,
          onChanged: (on) => log('FeatureFlagTile.onChanged(notes, $on)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'SettingsCallout',
    group: 'Settings',
    build: (context, log) => SettingsCallout(
      title: 'Restart',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          const Text(
            'Turn Quark off and back on, if something is not working the '
            'way it should.',
          ),
          FilledButton(
            onPressed: () => log('SettingsCallout child onPressed(restart)'),
            child: const Text('Restart'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'SettingsRow',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        SettingsRow(
          leading: const Icon(QuarkIcons.storage),
          title: const Text('Storage devices'),
          subtitle: const Text('View, mount and rename drives'),
          chevron: true,
          onTap: () => log('SettingsRow.onTap(storage)'),
        ),
        const Divider(height: 1),
        SettingsRow(
          leading: const Icon(QuarkIcons.restart),
          title: const Text('Reset this Quark'),
          subtitle: const Text('Erases every account, not just yours'),
          destructive: true,
          onTap: () => log('SettingsRow.onTap(reset)'),
        ),
        const Divider(height: 1),
        SettingsRow.toggle(
          title: const Text('Demo mode'),
          subtitle: const Text('Shows bundled sample photos and albums'),
          value: true,
          onChanged: (on) => log('SettingsRow.onChanged(demo, $on)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkThemeColorPicker',
    group: 'Settings',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        // A person's own picker: following the Quark until they choose.
        QuarkThemeColorPicker(
          value: QuarkThemeColor.violet,
          usingDefault: true,
          onChanged: (themeColor) => log(
            'QuarkThemeColorPicker.onChanged(${themeColor.storageValue})',
          ),
          onUseDefault: () => log('QuarkThemeColorPicker.onUseDefault'),
        ),
        const Divider(),
        // The admin's picker for the Quark's default, on a custom color. It
        // has no default to fall back to.
        QuarkThemeColorPicker(
          value: QuarkThemeColor.parse('#22aa44'),
          onChanged: (themeColor) => log(
            'QuarkThemeColorPicker.onChanged(${themeColor.storageValue})',
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'RecordListCard',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        RecordListCard(
          title: 'Sessions',
          subtitle: 'Where your account is signed in',
          keyPrefix: 'session',
          actionKey: 'revoke',
          actionIcon: QuarkIcons.logout,
          actionTooltip: 'Sign out',
          records: const [
            RecordListItem(
              id: 'current',
              title: 'This session',
              subtitle: 'Signed in 3 days ago · last used just now',
            ),
            RecordListItem(
              id: 'phone',
              title: 'Session',
              subtitle: 'Signed in last week · last used yesterday',
            ),
          ],
          onAction: (id) => log('RecordListCard.onAction($id)'),
          footer: TextButton(
            onPressed: () => log('RecordListCard footer onPressed'),
            child: const Text('Sign out everywhere else'),
          ),
        ),
        RecordListCard(
          title: 'Client connections',
          subtitle: '2 devices',
          collapsible: true,
          onRefresh: () => log('RecordListCard.onRefresh()'),
          emptyText: 'No devices recorded yet',
          keyPrefix: 'connected_device',
          actionKey: 'remove',
          actionIcon: QuarkIcons.delete_outline,
          actionTooltip: 'Remove from this list',
          records: const [
            RecordListItem(
              id: '1',
              title: 'This browser',
              subtitle: 'Chrome on macOS · last active just now',
              hasAction: false,
            ),
            RecordListItem(
              id: '2',
              title: 'Safari on iPhone',
              subtitle: 'Last active 2 hours ago',
            ),
          ],
          onAction: (id) => log('RecordListCard.onAction($id)'),
        ),
        RecordListCard(
          title: 'Sessions',
          subtitle: 'Where your account is signed in',
          isLoading: true,
          error: "Couldn't load your sessions.",
          keyPrefix: 'loading_session',
          actionKey: 'revoke',
          actionIcon: QuarkIcons.logout,
          actionTooltip: 'Sign out',
          records: const [],
          onAction: null,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'RemoteAccessDiagnosticsPanel',
    group: 'Settings',
    build: (context, log) => Column(
      spacing: 24,
      children: [
        RemoteAccessDiagnosticsPanel(
          diagnostics: const [
            RemoteAccessDiagnostic(
              id: 'turned_on',
              label: 'Turned on',
              value: 'Yes, by an admin',
              tone: RemoteAccessDiagnosticTone.good,
            ),
            RemoteAccessDiagnostic(
              id: 'connected',
              label: 'Connected',
              value: 'No',
              tone: RemoteAccessDiagnosticTone.problem,
            ),
            RemoteAccessDiagnostic(
              id: 'state',
              label: 'Status',
              value: "Couldn't connect: the Quark's sign-in was refused",
              tone: RemoteAccessDiagnosticTone.problem,
            ),
            RemoteAccessDiagnostic(
              id: 'set_up',
              label: 'Set up',
              value: 'Not finished',
              tone: RemoteAccessDiagnosticTone.warning,
            ),
            RemoteAccessDiagnostic(
              id: 'last_contact',
              label: 'Last connected',
              value: 'Today at 9:41',
            ),
          ],
          onTestConnection: () =>
              log('RemoteAccessDiagnosticsPanel.onTestConnection'),
          onCopyReport: () => log('RemoteAccessDiagnosticsPanel.onCopyReport'),
        ),
        RemoteAccessDiagnosticsPanel(
          diagnostics: const [
            RemoteAccessDiagnostic(
              id: 'paired',
              label: 'Paired',
              value: 'Yes',
              tone: RemoteAccessDiagnosticTone.good,
            ),
          ],
          isTesting: true,
          onTestConnection: () {},
          onCopyReport: () {},
          copyUnavailableReason: "This browser can't copy here.",
        ),
        const RemoteAccessDiagnosticsPanel(diagnostics: [], isLoading: true),
        const RemoteAccessDiagnosticsPanel(
          diagnostics: [],
          error: "Couldn't load remote access details.",
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'RemoteAccessMeasurePanel',
    group: 'Settings',
    build: (context, log) => Column(
      spacing: 24,
      children: [
        RemoteAccessMeasurePanel(
          networks: _measureNetworks,
          selectedNetworkId: 'mobile_data',
          onNetworkSelected: (id) =>
              log('RemoteAccessMeasurePanel.onNetworkSelected($id)'),
          readings: const [
            RemoteAccessMeasureReading(
              id: 'home_wifi',
              network: 'Home Wi-Fi',
              headline: 'On your home network',
              measured: '2026-12-24 09:41',
              details: [
                'Answers quickly (4 ms).',
                'About 310 Mbps. Fast: good for everything, video included.',
              ],
              tone: RemoteAccessDiagnosticTone.good,
            ),
            RemoteAccessMeasureReading(
              id: 'mobile_data',
              network: 'Mobile data',
              headline: 'Through a helper server',
              measured: '2026-12-24 12:05',
              details: [
                'Answers a little slowly (96 ms).',
                'About 6 Mbps. Fine for photos and music.',
                "This device couldn't reach your Quark directly on this "
                    'network, so everything takes a detour.',
              ],
              tone: RemoteAccessDiagnosticTone.warning,
            ),
          ],
          onMeasure: () => log('RemoteAccessMeasurePanel.onMeasure'),
          onCopyReport: () => log('RemoteAccessMeasurePanel.onCopyReport'),
        ),
        RemoteAccessMeasurePanel(
          networks: _measureNetworks,
          selectedNetworkId: 'home_wifi',
          onNetworkSelected: (_) {},
          readings: const [],
          isMeasuring: true,
          progress: 'Timing a download…',
          onMeasure: () {},
          onCopyReport: () {},
        ),
        RemoteAccessMeasurePanel(
          networks: _measureNetworks,
          selectedNetworkId: 'other_wifi',
          onNetworkSelected: (_) {},
          readings: const [],
          error: "Couldn't check the connection. Try again in a moment.",
          onMeasure: () {},
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkCustomDomainCard',
    group: 'Settings',
    build: (context, log) => Column(
      spacing: 16,
      children: [
        QuarkCustomDomainCard(
          status: CustomDomainVerificationStatus.unconfigured,
          onSave: (domain) => log('QuarkCustomDomainCard.onSave($domain)'),
        ),
        QuarkCustomDomainCard(
          status: CustomDomainVerificationStatus.notPropagated,
          domain: 'home.mydomain.com',
          cnameTarget: 'quark-abcd1234.tailnet.ts.net',
          onSave: (domain) => log('QuarkCustomDomainCard.onSave($domain)'),
          onClear: () => log('QuarkCustomDomainCard.onClear'),
          onCheckDns: () => log('QuarkCustomDomainCard.onCheckDns'),
          onCopy: (text) async => log('QuarkCustomDomainCard.onCopy($text)'),
        ),
        QuarkCustomDomainCard(
          status: CustomDomainVerificationStatus.verified,
          domain: 'home.mydomain.com',
          cnameTarget: 'quark-abcd1234.tailnet.ts.net',
          resolvedTarget: 'quark-abcd1234.tailnet.ts.net',
          onSave: (domain) => log('QuarkCustomDomainCard.onSave($domain)'),
          onClear: () => log('QuarkCustomDomainCard.onClear'),
          onCheckDns: () => log('QuarkCustomDomainCard.onCheckDns'),
          onCopy: (text) async => log('QuarkCustomDomainCard.onCopy($text)'),
        ),
        QuarkCustomDomainCard(
          status: CustomDomainVerificationStatus.mismatch,
          domain: 'home.mydomain.com',
          cnameTarget: 'quark-abcd1234.tailnet.ts.net',
          resolvedTarget: 'other.example.net',
          onSave: (domain) => log('QuarkCustomDomainCard.onSave($domain)'),
          onClear: () => log('QuarkCustomDomainCard.onClear'),
          onCheckDns: () => log('QuarkCustomDomainCard.onCheckDns'),
          onCopy: (text) async => log('QuarkCustomDomainCard.onCopy($text)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ConnectionServicePanel',
    group: 'Settings',
    build: (context, log) => Column(
      spacing: 16,
      children: [
        ConnectionServicePanel(
          kind: ConnectionServiceKind.standard,
          onSwitch: () => log('ConnectionServicePanel.onSwitch'),
          onUseOwnNetwork: () => log('ConnectionServicePanel.onUseOwnNetwork'),
        ),
        ConnectionServicePanel(
          kind: ConnectionServiceKind.custom,
          address: 'connect.example.org',
          onSwitch: () => log('ConnectionServicePanel.onSwitch'),
          onUseOwnNetwork: () => log('ConnectionServicePanel.onUseOwnNetwork'),
          onUseStandard: () => log('ConnectionServicePanel.onUseStandard'),
        ),
        ConnectionServicePanel(
          kind: ConnectionServiceKind.ownNetwork,
          onSwitch: () => log('ConnectionServicePanel.onSwitch'),
          onUseOwnNetwork: () => log('ConnectionServicePanel.onUseOwnNetwork'),
          onUseStandard: () => log('ConnectionServicePanel.onUseStandard'),
          onSignIn: () => log('ConnectionServicePanel.onSignIn'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ConnectionServiceDialog',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        for (final isOwnNetwork in [false, true])
          ConnectionServiceDialog(
            isOwnNetwork: isOwnNetwork,
            isAway: isOwnNetwork,
            onSubmit: (address, key) =>
                log('ConnectionServiceDialog.onSubmit($address)'),
            onCancel: () => log('ConnectionServiceDialog.onCancel'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'RemoteAccessPanel',
    group: 'Settings',
    build: (context, log) => Column(
      spacing: 16,
      children: [
        RemoteAccessPanel(
          state: RemoteAccessState.off,
          isAdmin: true,
          onSetUp: () => log('RemoteAccessPanel.onSetUp'),
        ),
        const RemoteAccessPanel(state: RemoteAccessState.off, isAdmin: false),
        RemoteAccessPanel(
          state: RemoteAccessState.on,
          isAdmin: true,
          onTurnOff: () => log('RemoteAccessPanel.onTurnOff'),
          household: 'household-0123456789abcdef',
          nodeName: 'quark-abcd1234',
          onCopySupportId: (text) async =>
              log('RemoteAccessPanel.onCopySupportId($text)'),
        ),
        RemoteAccessPanel(
          state: RemoteAccessState.failing,
          isAdmin: true,
          failure:
              "Remote access is on, but your Quark couldn't connect. You "
              "can't reach it away from home yet.",
          failureSteps: const [
            'Make sure your home internet is working.',
            'Try again. If the problem was temporary, this fixes it.',
          ],
          onTurnOff: () => log('RemoteAccessPanel.onTurnOff'),
          onTryAgain: () => log('RemoteAccessPanel.onTryAgain'),
          onGetHelp: () => log('RemoteAccessPanel.onGetHelp'),
        ),
        const RemoteAccessPanel(
          state: RemoteAccessState.off,
          isAdmin: true,
          unavailableReason:
              'Remote access is unavailable in multi-instance mode. Route '
              'external traffic through your load balancer.',
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'RemoteAccessSetupView',
    group: 'Settings',
    build: (context, log) => Column(
      spacing: 24,
      children: [
        for (final stage in RemoteAccessSetupStage.values) ...[
          Text(stage.name),
          RemoteAccessSetupView(
            stage: stage,
            onTurnOn: () => log('RemoteAccessSetupView.onTurnOn'),
            onNotNow: () => log('RemoteAccessSetupView.onNotNow'),
            onDone: () => log('RemoteAccessSetupView.onDone'),
          ),
        ],
      ],
    ),
  ),
  GalleryEntry(
    name: 'RemoteAccessTurnOffDialog',
    group: 'Settings',
    build: (context, log) => RemoteAccessTurnOffDialog(
      onCancel: () => log('RemoteAccessTurnOffDialog.onCancel'),
      onConfirm: () => log('RemoteAccessTurnOffDialog.onConfirm'),
    ),
  ),
  GalleryEntry(
    name: 'PinnedAppsPicker',
    group: 'Settings',
    build: (context, log) {
      var pinned = <GrantableApp>[GrantableApp.photos, GrantableApp.chat];
      return StatefulBuilder(
        builder: (context, setState) => PinnedAppsPicker(
          availableApps: const {
            GrantableApp.files,
            GrantableApp.photos,
            GrantableApp.calendar,
            GrantableApp.chat,
          },
          pinnedApps: pinned,
          onChanged: (next) {
            setState(() => pinned = next);
            log('PinnedAppsPicker.onChanged(${[for (final a in next) a.id]})');
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'AppLogPreviewDialog',
    group: 'Settings',
    build: (context, log) => AppLogPreviewDialog(
      text:
          '2026-12-15T09:00:00.000Z INFO App started\n'
          '2026-12-15T09:00:01.000Z INFO Startup: first frame 812ms after main\n'
          '2026-12-15T09:00:02.000Z ERROR Uncaught error in quark\n'
          'ApiException(500): load photos\n'
          'GET https://quark.local/api/v1/photos/[path] failed\n',
      supportAddress: 'support@autobutler.org',
      onSend: (_) => log('AppLogPreviewDialog.onSend'),
      onSave: () => log('AppLogPreviewDialog.onSave'),
      onCopy: (text) async => log('AppLogPreviewDialog.onCopy'),
      onClose: () => log('AppLogPreviewDialog.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'SupportInfoDialog',
    group: 'Settings',
    build: (context, log) => SupportInfoDialog(
      name: 'Home',
      address: 'https://quark.local',
      remoteAddress: 'http://100.64.0.7:80',
      household: 'household-0123456789abcdef',
      nodeName: 'quark-abcd1234',
      onCopy: (text) async => log('SupportInfoDialog.onCopy'),
      onClose: () => log('SupportInfoDialog.onClose'),
    ),
  ),
  GalleryEntry(
    name: 'SshAccessPanel',
    group: 'Settings',
    build: (context, log) => Column(
      children: [
        SshAccessPanel(
          enabled: true,
          keys: _gallerySshKeys,
          onEnabledChanged: (on) => log('SshAccessPanel.onEnabledChanged($on)'),
          onAddKey: () => log('SshAccessPanel.onAddKey'),
          onRemoveKey: (fingerprint) =>
              log('SshAccessPanel.onRemoveKey($fingerprint)'),
        ),
        const Divider(),
        const SshAccessPanel(
          unavailableReason:
              "Quark isn't running as a systemd service, so SSH access can't "
              'be managed here.',
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'QuarkCloudImportWizard',
    group: 'Settings',
    build: (context, log) => CloudImportWizardDemo(log: log),
  ),

  GalleryEntry(
    name: 'DeviceTag',
    group: 'Storage',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (serial, name) in const [
              ('', 'Internal'),
              ('A1B2', 'USB Backup'),
              ('C3D4', 'Photo Archive'),
            ])
              DeviceTag(
                key: ValueKey('device_tag_$serial'),
                label: name,
                color: DeviceTag.colorFor(context, serial),
              ),
          ],
        ),
        SizedBox(
          width: 180,
          child: Row(
            spacing: 8,
            children: [
              const Expanded(
                child: Text(
                  'vacation-2025.jpg',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Flexible(
                child: DeviceTag(
                  label: 'Very Long External Drive Name',
                  color: DeviceTag.colorFor(context, 'LONG1'),
                  tooltip: 'Very Long External Drive Name (LONG1)',
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'UploadTargetPicker',
    group: 'Storage',
    build: (context, log) => QuarkSheet(
      title: 'Upload to device',
      onClose: () => log('QuarkSheet.onClose'),
      child: UploadTargetPicker(
        targets: _galleryTargets,
        selected: _galleryTargets[1],
        onSelected: (t) => log('UploadTargetPicker.onSelected(${t.name})'),
        onCancel: () => log('UploadTargetPicker.onCancel'),
        onConfirm: () => log('UploadTargetPicker.onConfirm'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'UploadTargetPicker (notice)',
    group: 'Storage',
    build: (context, log) => QuarkSheet(
      title: 'Upload to device',
      onClose: () => log('QuarkSheet.onClose'),
      // The default drive is unplugged, so it is not listed at all.
      child: UploadTargetPicker(
        targets: [
          for (final target in _galleryTargets)
            if (!target.isDefault) target,
        ],
        notice: 'No default storage device is connected.',
        selected: _galleryTargets.first,
        onSelected: (t) => log('UploadTargetPicker.onSelected(${t.name})'),
        onCancel: () => log('UploadTargetPicker.onCancel'),
        onConfirm: () => log('UploadTargetPicker.onConfirm'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'BackupRunsList',
    group: 'Storage',
    build: (context, log) {
      var expanded = true;
      const runs = [
        BackupRunItem(
          id: '2026-11-02 09.00',
          time: 'Nov 2, 09.00',
          size: '1.2 GB',
          drives: 'Built-in storage, Photos',
        ),
        BackupRunItem(
          id: '2026-10-26 09.00',
          time: 'Oct 26, 09.00',
          size: '1.1 GB',
          drives: 'Built-in storage',
        ),
      ];
      return StatefulBuilder(
        builder: (context, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BackupRunsList(
              id: 'gallery',
              summary: '2 backups · newest Nov 2',
              runs: runs,
              expanded: expanded,
              onExpandedChanged: (open) {
                log('BackupRunsList.onExpandedChanged($open)');
                setState(() => expanded = open);
              },
              onDelete: (run) => log('BackupRunsList.onDelete($run)'),
            ),
            const SizedBox(height: 12),
            BackupRunsList(
              id: 'empty',
              summary: 'No backups yet',
              runs: const [],
              expanded: false,
              onExpandedChanged: (open) => log('BackupRunsList.empty($open)'),
            ),
            const SizedBox(height: 12),
            BackupRunsList(
              id: 'error',
              summary: '',
              runs: const [],
              expanded: false,
              error: "Couldn't list the backups.",
              onExpandedChanged: (open) => log('BackupRunsList.error($open)'),
            ),
          ],
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'BackupRunPicker',
    group: 'Storage',
    build: (context, log) {
      var selected = '2026-11-02 09.00';
      return StatefulBuilder(
        builder: (context, setState) => BackupRunPicker(
          runs: const [
            BackupRunItem(
              id: '2026-11-02 09.00',
              time: 'Nov 2, 09.00',
              size: '1.2 GB',
            ),
            BackupRunItem(
              id: '2026-10-26 09.00',
              time: 'Oct 26, 09.00',
              size: '1.1 GB',
            ),
          ],
          selected: selected,
          onSelected: (run) {
            log('BackupRunPicker.onSelected($run)');
            setState(() => selected = run);
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'DriveBackupChip',
    group: 'Storage',
    build: (context, log) {
      var expanded = false;
      return StatefulBuilder(
        builder: (context, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DriveBackupChip(
              id: 'none',
              level: DataProtectionLevel.unprotected,
              label: 'Not backed up',
              expanded: false,
              onExpandedChanged: (open) => log('DriveBackupChip.none($open)'),
            ),
            const SizedBox(height: 12),
            DriveBackupChip(
              id: 'gallery',
              level: DataProtectionLevel.basic,
              label: 'Backed up Nov 2 · Backup A',
              copies: const [
                'Backup A · Nov 2',
                'Office · Sep 1 · This copy is more than 30 days old.',
              ],
              expanded: expanded,
              onExpandedChanged: (open) {
                log('DriveBackupChip.onExpandedChanged($open)');
                setState(() => expanded = open);
              },
            ),
          ],
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'DriveHealthDetail',
    group: 'Storage',
    build: (context, log) {
      var expanded = false;
      return StatefulBuilder(
        builder: (context, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DriveHealthDetail(
              id: 'gallery',
              health: const DriveHealth(
                verdict: DriveHealthVerdict.replaceSoon,
                reason: 'This spinning drive is heavily used.',
                smartStatus: 'failed',
                reallocatedSectors: 12,
                pendingSectors: 3,
                powerOnHours: 60000,
                temperatureCelsius: 41,
                media: 'spinning',
                linkSpeed: 'USB 2.0',
                speedClass: 'slow',
              ),
              expanded: expanded,
              onExpandedChanged: (open) {
                log('DriveHealthDetail.onExpandedChanged($open)');
                setState(() => expanded = open);
              },
            ),
            const SizedBox(height: 16),
            const Text('Reduced motion'),
            MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: DriveHealthDetail(
                id: 'reduced',
                health: const DriveHealth(
                  verdict: DriveHealthVerdict.unknown,
                  reason: 'The health tool is not installed.',
                  speedClass: 'unknown',
                ),
                expanded: true,
                onExpandedChanged: (open) =>
                    log('DriveHealthDetail.reduced($open)'),
              ),
            ),
          ],
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'DriveHealthAcknowledgment',
    group: 'Storage',
    build: (context, log) => DriveHealthAcknowledgment(
      verdict: DriveHealthVerdict.replaceSoon,
      reason: 'This spinning drive is heavily used.',
      strongerWarning: true,
      requiresAcknowledgment: true,
      keepsExistingFiles: true,
      addsBackup: true,
      onConfirm: () => log('DriveHealthAcknowledgment.onConfirm'),
      onCancel: () => log('DriveHealthAcknowledgment.onCancel'),
    ),
  ),

  GalleryEntry(
    name: 'DriveRestoreFoundCard',
    group: 'Storage',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DriveRestoreFoundCard(
          driveName: 'Backup A',
          lastBackup: 'Nov 2, 2026',
          onRestore: () => log('DriveRestoreFoundCard.onRestore'),
        ),
        const SizedBox(height: 12),
        const DriveRestoreFoundCard(
          id: 'old',
          driveName: 'Old backup',
          unavailableReason:
              'This drive was made before Backup Keys, so only the Quark '
              'that wrote it can open it.',
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'DriveRestoreKeyForm',
    group: 'Storage',
    build: (context, log) {
      var typed = '';
      return StatefulBuilder(
        builder: (context, setState) {
          final words = typed.trim().isEmpty
              ? const <String>[]
              : typed.trim().split(RegExp(r'\s+'));
          return DriveRestoreKeyForm(
            driveName: 'Backup A',
            wordsEntered: words.length,
            unknownWords: [
              for (final word in words)
                if (word.length < 3) word,
            ],
            error: words.length == 16
                ? 'Those words do not open this drive.'
                : null,
            earlierBackups: const [
              BackupRunItem(id: '2026-11-01 09.00', time: 'Nov 1, 09.00'),
            ],
            onChanged: (value) {
              log('DriveRestoreKeyForm.onChanged');
              setState(() => typed = value);
            },
            onSubmit: words.length == 16
                ? () => log('DriveRestoreKeyForm.onSubmit')
                : null,
            onCancel: () => log('DriveRestoreKeyForm.onCancel'),
            onTryEarlier: (id) => log('DriveRestoreKeyForm.onTryEarlier $id'),
          );
        },
      );
    },
  ),
  GalleryEntry(
    name: 'DriveRestoreConfirmation',
    group: 'Storage',
    build: (context, log) {
      var toBuiltIn = true;
      var restoring = false;
      return StatefulBuilder(
        builder: (context, setState) => DriveRestoreConfirmation(
          driveName: 'Backup A',
          backupTime: 'Nov 2, 2026',
          accounts: 3,
          admins: const ['ada'],
          folders: const [
            DriveRestoreFolderItem(name: 'Built-in storage', size: '1.2 GB'),
            DriveRestoreFolderItem(
              name: 'Photos',
              size: '40 GB',
              attached: false,
            ),
          ],
          totalSize: '41.2 GB',
          missingToBuiltIn: toBuiltIn,
          isRestoring: restoring,
          onMissingToBuiltInChanged: (value) {
            log('DriveRestoreConfirmation.onMissingToBuiltInChanged $value');
            setState(() => toBuiltIn = value);
          },
          onRestore: () {
            log('DriveRestoreConfirmation.onRestore');
            setState(() => restoring = true);
          },
          onBack: () => log('DriveRestoreConfirmation.onBack'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'DriveRestoreStatusBanner',
    group: 'Storage',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const DriveRestoreStatusBanner(
          phase: DriveRestoreBannerPhase.copying,
          driveName: 'Backup A',
          progress: 0.4,
        ),
        const SizedBox(height: 12),
        DriveRestoreStatusBanner(
          phase: DriveRestoreBannerPhase.interrupted,
          driveName: 'Backup A',
          onRetry: () => log('DriveRestoreStatusBanner.onRetry'),
        ),
        const SizedBox(height: 12),
        DriveRestoreStatusBanner(
          phase: DriveRestoreBannerPhase.done,
          driveName: 'Backup A',
          filesRestored: 4212,
          leftOut: const ['Photos'],
          onDismiss: () => log('DriveRestoreStatusBanner.onDismiss'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'DriveRestoreKeyReveal',
    group: 'Storage',
    build: (context, log) {
      List<String>? words;
      return StatefulBuilder(
        builder: (context, setState) => DriveRestoreKeyReveal(
          words: words,
          onSubmit: (password) {
            log('DriveRestoreKeyReveal.onSubmit');
            setState(
              () => words = const [
                'abandon',
                'ability',
                'able',
                'about',
                'above',
                'absent',
                'absorb',
                'abstract',
                'absurd',
                'abuse',
                'access',
                'accident',
                'account',
                'accuse',
                'achieve',
                'acid',
              ],
            );
          },
          onClose: () {
            log('DriveRestoreKeyReveal.onClose');
            setState(() => words = null);
          },
        ),
      );
    },
  ),

  GalleryEntry(
    name: 'DataProtectionMeter',
    group: 'System',
    build: (context, log) {
      var level = DataProtectionLevel.basic;
      return StatefulBuilder(
        builder: (context, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DataProtectionMeter(level: level),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final choice in DataProtectionLevel.values)
                  FilledButton(
                    onPressed: () {
                      log('DataProtectionMeter ${choice.name}');
                      setState(() => level = choice);
                    },
                    child: Text(choice.label),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            const Text('Reduced motion'),
            MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: const DataProtectionMeter(
                id: 'reduced',
                level: DataProtectionLevel.protected,
              ),
            ),
          ],
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'DataProtectionStatusCard',
    group: 'System',
    build: (context, log) => DataProtectionStatusCard(
      level: DataProtectionLevel.basic,
      sentence:
          'Your files are on 2 drives. Add a second backup drive and keep it somewhere else.',
      nextStepLabel: 'Assign the backup role',
      onNextStep: () => log('DataProtectionStatusCard.onNextStep'),
      onBackUpNow: () => log('DataProtectionStatusCard.onBackUpNow'),
      onExplain: () => log('DataProtectionStatusCard.onExplain'),
    ),
  ),
  GalleryEntry(
    name: 'OffsiteBackupCard',
    group: 'System',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        OffsiteBackupCard(
          headline: 'Not set up',
          detail:
              'Keep a locked copy of everything somewhere other than your home.',
          onSetUp: () => log('OffsiteBackupCard.onSetUp'),
        ),
        OffsiteBackupCard(
          headline: 'Last copy: today at 3:12 AM',
          detail: 'Next copy tonight, between 1 and 6 in the morning.',
          tone: OffsiteBackupTone.good,
          onBackUpNow: () => log('OffsiteBackupCard.onBackUpNow'),
          onChange: () => log('OffsiteBackupCard.onChange'),
          onTurnOff: () => log('OffsiteBackupCard.onTurnOff'),
        ),
        OffsiteBackupCard(
          headline: 'The copy has stopped',
          detail:
              'Your storage provider did not accept the keys. Choose Change and enter them again.',
          tone: OffsiteBackupTone.problem,
          onBackUpNow: () => log('OffsiteBackupCard.onBackUpNow'),
          onChange: () => log('OffsiteBackupCard.onChange'),
          onTurnOff: () => log('OffsiteBackupCard.onTurnOff'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'OffsiteBackupSetupForm',
    group: 'System',
    build: (context, log) => SingleChildScrollView(
      child: OffsiteBackupSetupForm(
        onSubmit: (values) => log(
          'OffsiteBackupSetupForm.onSubmit(${values.provider.name}, '
          '${values.bucket}, ${values.schedule.name}, ${values.speed.name})',
        ),
        onCancel: () => log('OffsiteBackupSetupForm.onCancel'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'BackupRecoveryKeyStep',
    group: 'System',
    build: (context, log) {
      var confirming = false;
      return StatefulBuilder(
        builder: (context, setState) => BackupRecoveryKeyStep(
          words: const [
            'amber',
            'basket',
            'candle',
            'daisy',
            'ember',
            'fabric',
            'garden',
            'harbor',
            'island',
            'jacket',
            'kettle',
            'ladder',
            'marble',
            'needle',
            'orchard',
            'pebble',
          ],
          checkIndexes: const [2, 7, 13],
          confirming: confirming,
          onContinue: () {
            log('BackupRecoveryKeyStep.onContinue');
            setState(() => confirming = true);
          },
          onBack: () {
            log('BackupRecoveryKeyStep.onBack');
            setState(() => confirming = false);
          },
          onConfirm: (typed) =>
              log('BackupRecoveryKeyStep.onConfirm(${typed.join(', ')})'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'DataProtectionExplainerSheet',
    group: 'System',
    build: (context, log) => QuarkSheet(
      title: 'Why two backup drives?',
      onClose: () => log('DataProtectionExplainerSheet.onClose'),
      child: const DataProtectionExplainerSheet(),
    ),
  ),
  GalleryEntry(
    name: 'QuarkFeaturesSection',
    group: 'System',
    build: (context, log) {
      var expanded = false;
      return StatefulBuilder(
        builder: (context, setState) => QuarkFeaturesSection(
          checkedAt: DateTime.utc(2026, 8, 28, 22, 10),
          now: DateTime.utc(2026, 8, 28, 22, 12),
          features: const [
            FeatureCapabilityItem(
              id: 'video.thumbnails',
              name: 'Video thumbnails',
              description: 'Preview images for videos in Photos and Files.',
              status: FeatureHealthStatus.ok,
              impact: 'Videos show a generic placeholder.',
              checkIds: [],
            ),
            FeatureCapabilityItem(
              id: 'photos.raw',
              name: 'RAW photo previews',
              description:
                  'Generate previews for camera RAW files without an embedded JPEG.',
              status: FeatureHealthStatus.degraded,
              impact:
                  'Camera RAW files without an embedded preview cannot be rendered.',
              checkIds: ['raw.converter'],
            ),
            FeatureCapabilityItem(
              id: 'backups.snapshots',
              name: 'Encrypted snapshot backups',
              description:
                  'Back up files and database dumps to an external backup drive.',
              status: FeatureHealthStatus.unavailable,
              impact: 'Snapshot backups cannot run until tools are installed.',
              checkIds: ['bin.postgres_tools'],
            ),
            FeatureCapabilityItem(
              id: 'backups.bundle',
              name: 'Full server export & restore',
              description: 'Export or migrate this Quark to another machine.',
              status: FeatureHealthStatus.unavailable,
              impact: 'Database export bundles cannot run.',
              checkIds: ['bin.postgres_tools'],
            ),
          ],
          checks: const [
            FeatureCheckItem(
              id: 'raw.converter',
              name: 'RAW converter',
              status: FeatureHealthStatus.degraded,
              detail: 'neither dcraw nor exiftool found on PATH',
              fix: FeatureFixItem(
                summary: 'Install dcraw or exiftool',
                command: 'sudo apt install dcraw',
              ),
            ),
            FeatureCheckItem(
              id: 'bin.postgres_tools',
              name: 'PostgreSQL client tools',
              status: FeatureHealthStatus.unavailable,
              detail: 'pg_dump and pg_restore not found on PATH',
              fix: FeatureFixItem(
                summary: 'Install PostgreSQL client tools',
                command: 'sudo apt install postgresql-client',
              ),
            ),
          ],
          onRecheck: () => log('QuarkFeaturesSection.onRecheck'),
          onCopyCommand: (cmd) async =>
              log('QuarkFeaturesSection.onCopyCommand($cmd)'),
          workingExpanded: expanded,
          onToggleWorking: () {
            setState(() => expanded = !expanded);
            log('QuarkFeaturesSection.onToggleWorking($expanded)');
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkUpdatesStatusCard',
    group: 'System',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        QuarkUpdatesStatusCard(
          state: QuarkUpdateState.updateReady,
          headline: 'Update ready',
          message:
              'Version v0.43.0 is ready and will finish installing when '
              'the device restarts.',
          installedVersion: 'v0.42.0',
          availableVersion: 'v0.43.0',
          lastCheckedLabel: 'Last checked: Dec 18, 2026 at 3:00 AM',
          canCheckNow: true,
          canRestartDevice: true,
          onCheckNow: () => log('QuarkUpdatesStatusCard.onCheckNow'),
          onRestartDevice: () => log('QuarkUpdatesStatusCard.onRestartDevice'),
          onOpenInstalledReleaseNotes: () =>
              log('QuarkUpdatesStatusCard.onOpenInstalledReleaseNotes'),
          onOpenAvailableReleaseNotes: () =>
              log('QuarkUpdatesStatusCard.onOpenAvailableReleaseNotes'),
        ),
        const SizedBox(height: 16),
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: QuarkUpdatesStatusCard(
            state: QuarkUpdateState.installing,
            headline: 'Installing update (reduced motion)',
            message: 'Checking for updates...',
            installedVersion: 'v0.42.0',
            canDefer: true,
            onDefer: () => log('QuarkUpdatesStatusCard.onDefer'),
          ),
        ),
        const SizedBox(height: 16),
        const QuarkUpdatesStatusCard(
          state: QuarkUpdateState.rolledBack,
          headline: 'Returned to previous version',
          message:
              "The last update didn't start properly, so Quark went back to "
              'the previous version and kept your files safe.',
          installedVersion: 'v0.42.0',
          canCheckNow: false,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'BluetoothSpeakerCard',
    group: 'System',
    build: (context, log) => BluetoothSpeakerCard(
      speaker: const BluetoothSpeakerItem(
        id: 'AA:BB:CC:DD:EE:FF',
        name: 'Kitchen Speaker',
        connected: true,
        battery: 80,
      ),
      onTestSound: () => log('BluetoothSpeakerCard.onTestSound'),
      onForget: () => log('BluetoothSpeakerCard.onForget'),
    ),
  ),
  GalleryEntry(
    name: 'BluetoothSpeakerScanList',
    group: 'System',
    build: (context, log) => BluetoothSpeakerScanList(
      speakers: const [
        BluetoothSpeakerItem(id: 'A1', name: 'Kitchen Speaker'),
        BluetoothSpeakerItem(id: 'B2', name: 'JBL Flip 6 (EE:FF)'),
      ],
      isScanning: true,
      hasScanned: true,
      onFindSpeakers: () => log('BluetoothSpeakerScanList.onFindSpeakers'),
      onPair: (speaker) =>
          log('BluetoothSpeakerScanList.onPair(${speaker.name})'),
    ),
  ),
  GalleryEntry(
    name: 'SpeakerChimePrompt',
    group: 'System',
    build: (context, log) => SpeakerChimePrompt(
      speakerName: 'Kitchen Speaker',
      onKeep: () => log('SpeakerChimePrompt.onKeep'),
      onForget: () => log('SpeakerChimePrompt.onForget'),
      onPlayAgain: () => log('SpeakerChimePrompt.onPlayAgain'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkAutoUpdateSettingsCard',
    group: 'System',
    build: (context, log) {
      var enabled = true;
      var quietHour = 3;
      var inUtc = true;
      const options = [
        QuarkQuietHourOption(hour: 0, label: '12:00 AM (Midnight)'),
        QuarkQuietHourOption(hour: 2, label: '2:00 AM'),
        QuarkQuietHourOption(hour: 3, label: '3:00 AM (Recommended)'),
        QuarkQuietHourOption(hour: 4, label: '4:00 AM'),
      ];
      return StatefulBuilder(
        builder: (context, setState) => QuarkAutoUpdateSettingsCard(
          isAvailable: true,
          enabled: enabled,
          quietHour: quietHour,
          scheduleSummary: enabled
              ? 'Quark will install updates overnight around $quietHour:00 AM, '
                    'only when nobody is uploading or backing up.'
              : 'Turn this on so Quark keeps itself up to date while you sleep.',
          quietHourOptions: options,
          timeZoneNote: enabled && inUtc
              ? 'This hour is in UTC, not your own time.'
              : null,
          onUseLocalTime: () {
            setState(() => inUtc = false);
            log('QuarkAutoUpdateSettingsCard.onUseLocalTime()');
          },
          onEnabledChanged: (value) {
            setState(() => enabled = value);
            log('QuarkAutoUpdateSettingsCard.onEnabledChanged($value)');
          },
          onQuietHourChanged: (hour) {
            setState(() => quietHour = hour);
            log('QuarkAutoUpdateSettingsCard.onQuietHourChanged($hour)');
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'QuarkUpdateActivityList',
    group: 'System',
    build: (context, log) => const QuarkUpdateActivityList(
      items: [
        QuarkUpdateActivityItem(
          id: 1,
          title: 'Automatic update check',
          statusLabel: 'Update ready',
          state: QuarkUpdateState.updateReady,
          detail:
              'Version v0.43.0 is ready and will finish installing when '
              'the device restarts.',
          timestampLabel: 'Dec 18, 2026 at 3:02 AM',
        ),
        QuarkUpdateActivityItem(
          id: 2,
          title: 'Manual update check',
          statusLabel: 'Up to date',
          state: QuarkUpdateState.upToDate,
          detail: 'Quark is up to date.',
          timestampLabel: 'Dec 16, 2026 at 8:15 PM',
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'UserList',
    group: 'Users',
    build: (context, log) => UserList(
      users: const [
        UserAccountItem(username: 'ada', isAdmin: true),
        UserAccountItem(username: 'grace', isAdmin: true),
        UserAccountItem(
          username: 'bob',
          shortRecoveryPhrase: true,
          apps: {GrantableApp.photos, GrantableApp.chat},
          landingApp: GrantableApp.chat,
        ),
        UserAccountItem(
          username: 'cy',
          status: UserAccountStatus.disabled,
          apps: {},
        ),
      ],
      selfUsername: 'ada',
      onMessage: (username) => log('UserList.onMessage($username)'),
      onEditApps: (username) => log('UserList.onEditApps($username)'),
      onPromote: (username) => log('UserList.onPromote($username)'),
      onDemote: (username) => log('UserList.onDemote($username)'),
      onDisable: (username) => log('UserList.onDisable($username)'),
      onEnable: (username) => log('UserList.onEnable($username)'),
      onDelete: (username) => log('UserList.onDelete($username)'),
    ),
  ),
  GalleryEntry(
    name: 'AccountAppsPicker',
    group: 'Users',
    build: (context, log) {
      var selected = const {GrantableApp.photos, GrantableApp.chat};
      return StatefulBuilder(
        builder: (context, setState) => AccountAppsPicker(
          selected: selected,
          onChanged: (next) {
            setState(() => selected = next);
            log('AccountAppsPicker.onChanged(${GrantableApp.toIds(next)})');
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'LandingAppPicker',
    group: 'Users',
    build: (context, log) {
      GrantableApp? selected = GrantableApp.chat;
      return StatefulBuilder(
        builder: (context, setState) => LandingAppPicker(
          availableApps: const {
            GrantableApp.files,
            GrantableApp.photos,
            GrantableApp.chat,
          },
          selected: selected,
          onChanged: (next) {
            setState(() => selected = next);
            log('LandingAppPicker.onChanged(${next?.id ?? 'automatic'})');
          },
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'AccountAppsDialog',
    group: 'Users',
    build: (context, log) => AccountAppsDialog(
      title: 'Apps for bob',
      submitLabel: 'Save',
      initialApps: const {GrantableApp.photos, GrantableApp.chat},
      initialLandingApp: GrantableApp.chat,
      onSubmit: (selection) => log(
        'AccountAppsDialog.onSubmit('
        '${GrantableApp.toIds(selection.apps)}, '
        '${selection.landingApp?.id ?? 'automatic'}, '
        'changed=${selection.landingAppChanged})',
      ),
      onCancel: () => log('AccountAppsDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'PendingRequestList',
    group: 'Users',
    build: (context, log) => PendingRequestList(
      requests: const [
        UserAccountItem(username: 'dee', status: UserAccountStatus.pending),
        UserAccountItem(username: 'eli', status: UserAccountStatus.pending),
      ],
      busyUsernames: const {'eli'},
      onApprove: (username) => log('PendingRequestList.onApprove($username)'),
      onDeny: (username) => log('PendingRequestList.onDeny($username)'),
    ),
  ),
  GalleryEntry(
    name: 'AccessRequestsTile',
    group: 'Users',
    build: (context, log) => AccessRequestsTile(
      enabled: true,
      onChanged: (enabled) => log('AccessRequestsTile.onChanged($enabled)'),
    ),
  ),
  GalleryEntry(
    name: 'SharedScreensTile',
    group: 'Users',
    build: (context, log) => SharedScreensTile(
      enabled: false,
      onChanged: (enabled) => log('SharedScreensTile.onChanged($enabled)'),
    ),
  ),
  GalleryEntry(
    name: 'DefaultAppsTile',
    group: 'Users',
    build: (context, log) => DefaultAppsTile(
      apps: const {GrantableApp.files, GrantableApp.photos, GrantableApp.chat},
      onEdit: () => log('DefaultAppsTile.onEdit'),
    ),
  ),
  GalleryEntry(
    name: 'HouseholdSheetTile',
    group: 'Users',
    build: (context, log) =>
        HouseholdSheetTile(onPrint: () => log('HouseholdSheetTile.onPrint')),
  ),
  GalleryEntry(
    name: 'HouseholdSheetDialog',
    group: 'Users',
    build: (context, log) => HouseholdSheetDialog(
      quarkName: 'Our Quark',
      homeAddress: 'https://quark.local',
      quarkId: 'ABCD-EFGH-IJKL-MNOP',
      adminUsernames: const ['ada'],
      hasOnlyOneAdmin: true,
      onNameSecondAdult: () => log('HouseholdSheetDialog.onNameSecondAdult'),
      onPrint: (fields) =>
          log('HouseholdSheetDialog.onPrint(${fields.quarkLocation})'),
      onCancel: () => log('HouseholdSheetDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'CreateUserDialog',
    group: 'Users',
    build: (context, log) => CreateUserDialog(
      onSubmit: (input) => log('CreateUserDialog.onSubmit(${input.username})'),
      onCancel: () => log('CreateUserDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'InviteUserDialog',
    group: 'Users',
    build: (context, log) => InviteUserDialog(
      onSubmit: (input) => log('InviteUserDialog.onSubmit(${input.username})'),
      onCancel: () => log('InviteUserDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'ShareInvitationDialog',
    group: 'Users',
    build: (context, log) => ShareInvitationDialog(
      username: 'grandma',
      qrLink:
          'quark://app/invite?v=1&n=kitchen&h=kitchen.local&c=abcdef2345678901',
      expiresLabel: 'Works once, for 7 days.',
      onCopyLink: () => log('ShareInvitationDialog.onCopyLink'),
      onCopyCode: () => log('ShareInvitationDialog.onCopyCode'),
      onDone: () => log('ShareInvitationDialog.onDone'),
    ),
  ),
  GalleryEntry(
    name: 'PendingInvitationList',
    group: 'Users',
    build: (context, log) => PendingInvitationList(
      invitations: const [
        PendingInvitationItem(
          id: 1,
          username: 'grandma',
          expiresLabel: 'Expires in 6 days',
        ),
        PendingInvitationItem(
          id: 2,
          username: 'grandpa',
          expiresLabel: 'Expires in 2 days',
        ),
      ],
      busyIds: const {2},
      onCancel: (id) => log('PendingInvitationList.onCancel($id)'),
    ),
  ),
  GalleryEntry(
    name: 'InvitationOnboardingView',
    group: 'Users',
    build: (context, log) => InvitationOnboardingView(
      step: InvitationOnboardingStep.recoveryPhrase,
      username: 'grandma',
      quarkName: 'kitchen',
      recoveryPhrase:
          'apple-banana-cedar-delta-ember-forest-garden-harbor-'
          'island-jasmine-kettle-lemon-meadow-nectar-olive-pebble',
      remoteAccessReady: true,
      onSubmitCode: (code) =>
          log('InvitationOnboardingView.onSubmitCode($code)'),
      onSubmitPassword: (_) => log('InvitationOnboardingView.onSubmitPassword'),
      onAcknowledgedChanged: (v) =>
          log('InvitationOnboardingView.onAcknowledgedChanged($v)'),
      onContinueFromPhrase: () =>
          log('InvitationOnboardingView.onContinueFromPhrase'),
      onCopyPhrase: () => log('InvitationOnboardingView.onCopyPhrase'),
      onSavePhrase: () => log('InvitationOnboardingView.onSavePhrase'),
      onEnableBackup: () => log('InvitationOnboardingView.onEnableBackup'),
      onSkipBackup: () => log('InvitationOnboardingView.onSkipBackup'),
      onOpenPhotos: () => log('InvitationOnboardingView.onOpenPhotos'),
      onSignIn: () => log('InvitationOnboardingView.onSignIn'),
    ),
  ),
  GalleryEntry(
    name: 'InvitationBackupStep',
    group: 'Users',
    build: (context, log) => InvitationBackupStep(
      onEnableBackup: () => log('InvitationBackupStep.onEnableBackup'),
      onSkip: () => log('InvitationBackupStep.onSkip'),
      onOpenPhotos: () => log('InvitationBackupStep.onOpenPhotos'),
    ),
  ),
  GalleryEntry(
    name: 'ActivityList',
    group: 'Users',
    build: (context, log) => ActivityList(
      items: const [
        ActivityItem(
          id: 3,
          icon: QuarkIcons.lock_outline,
          text: 'Your password was changed.',
          when: '5 minutes ago',
        ),
        ActivityItem(
          id: 2,
          icon: QuarkIcons.share_outlined,
          text: 'Alex changed who can open your folder Home › Taxes.',
          when: 'Yesterday',
        ),
        ActivityItem(
          id: 1,
          icon: QuarkIcons.person_outline,
          text: 'Alex made you an admin.',
          when: '3 days ago',
        ),
      ],
      hasMore: true,
      onShowOlder: () => log('ActivityList.onShowOlder'),
    ),
  ),
  GalleryEntry(
    name: 'GroupList',
    group: 'Users',
    build: (context, log) => GroupList(
      groups: const [
        GroupItem(id: 1, name: 'everyone', isBuiltin: true),
        GroupItem(
          id: 2,
          name: 'Family',
          members: [
            PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada'),
            PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'bob'),
          ],
        ),
        GroupItem(id: 3, name: 'Book club'),
      ],
      onCreate: () => log('GroupList.onCreate'),
      onMembers: (id) => log('GroupList.onMembers($id)'),
      onRename: (id) => log('GroupList.onRename($id)'),
      onDelete: (id) => log('GroupList.onDelete($id)'),
    ),
  ),
  GalleryEntry(
    name: 'PrincipalPicker',
    group: 'Users',
    build: (context, log) => PrincipalPicker(
      options: const [
        PrincipalItem(
          kind: PrincipalKind.group,
          id: 1,
          name: 'everyone',
          isBuiltin: true,
        ),
        PrincipalItem(kind: PrincipalKind.group, id: 2, name: 'Family'),
        PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada'),
        PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'bob'),
      ],
      selected: const PrincipalItem(
        kind: PrincipalKind.group,
        id: 2,
        name: 'Family',
      ),
      onSelected: (principal) =>
          log('PrincipalPicker.onSelected(${principal.keySuffix})'),
    ),
  ),
  GalleryEntry(
    name: 'GroupMembersSheet',
    group: 'Users',
    build: (context, log) => QuarkSheet(
      title: 'Members of Family',
      onClose: () => log('QuarkSheet.onClose'),
      child: GroupMembersSheet(
        group: const GroupItem(
          id: 2,
          name: 'Family',
          members: [
            PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada'),
            PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'bob'),
          ],
        ),
        candidates: const [
          PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada'),
          PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'bob'),
          PrincipalItem(kind: PrincipalKind.user, id: 3, name: 'cy'),
          PrincipalItem(kind: PrincipalKind.user, id: 4, name: 'dee'),
        ],
        busyIds: const {2},
        onAdd: (userId) => log('GroupMembersSheet.onAdd($userId)'),
        onRemove: (userId) => log('GroupMembersSheet.onRemove($userId)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'PhotoLocationDialog',
    group: 'Photos',
    build: (context, log) => PhotoLocationDialog(
      title: 'Location',
      latitude: 48.8584,
      longitude: 2.2945,
      onSet: (p) =>
          log('PhotoLocationDialog.onSet(${p.latitude}, ${p.longitude})'),
      onRemove: () => log('PhotoLocationDialog.onRemove'),
      onRevert: () => log('PhotoLocationDialog.onRevert'),
      onCancel: () => log('PhotoLocationDialog.onCancel'),
    ),
  ),

  GalleryEntry(
    name: 'QuarkNameDialog',
    group: 'Core',
    build: (context, log) => QuarkNameDialog(
      title: 'Rename Family',
      label: 'Group name',
      submitLabel: 'Rename',
      initialName: 'Family',
      maxLength: 64,
      validator: (name) =>
          name.contains('/') ? 'Group names cannot contain a slash.' : null,
      notice: (name) => name == 'Friends'
          ? 'Friends is already a group. This joins the two.'
          : null,
      onSubmit: (name) => log('QuarkNameDialog.onSubmit($name)'),
      onCancel: () => log('QuarkNameDialog.onCancel'),
    ),
  ),

  GalleryEntry(
    name: 'QuarkDropdownField',
    group: 'Core',
    build: (context, log) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkDropdownField<int>(
          key: const ValueKey('settings_refresh_interval'),
          initialValue: 15,
          items: const [
            DropdownMenuItem(value: 0, child: Text('Disabled')),
            DropdownMenuItem(value: 15, child: Text('15 seconds')),
            DropdownMenuItem(value: 60, child: Text('1 minute')),
          ],
          onChanged: (v) => log('QuarkDropdownField.onChanged($v)'),
        ),
        QuarkDropdownField<String>(
          key: const ValueKey('backup_run_picker'),
          labelText: 'Backup',
          initialValue: 'a',
          items: const [
            DropdownMenuItem(value: 'a', child: Text('Today 09:00 · 2 GB')),
            DropdownMenuItem(value: 'b', child: Text('Yesterday · 1.9 GB')),
          ],
          onChanged: (v) => log('QuarkDropdownField.onChanged($v)'),
        ),
        const QuarkDropdownField<String>(
          labelText: 'Update Quark to version (disabled)',
          initialValue: '1.0.0',
          items: [DropdownMenuItem(value: '1.0.0', child: Text('1.0.0'))],
          onChanged: null,
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkSegmentedChoice',
    group: 'Core',
    build: (context, log) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkSegmentedChoice<String>(
          segments: const [
            ButtonSegment(value: 'none', label: Text('Never', maxLines: 1)),
            ButtonSegment(value: 'daily', label: Text('Daily', maxLines: 1)),
            ButtonSegment(value: 'weekly', label: Text('Weekly', maxLines: 1)),
            ButtonSegment(
              value: 'monthly',
              label: Text('Monthly', maxLines: 1),
            ),
          ],
          selected: 'weekly',
          onChanged: (v) => log('QuarkSegmentedChoice.onChanged($v)'),
        ),
        QuarkSegmentedChoice<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Never', maxLines: 1)),
            ButtonSegment(value: true, label: Text('On a date', maxLines: 1)),
          ],
          selected: false,
          onChanged: (v) => log('QuarkSegmentedChoice.onChanged($v)'),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkPlaybackSpeedMenu',
    group: 'Core',
    build: (context, log) => Row(
      spacing: 12,
      children: [
        QuarkPlaybackSpeedMenu(
          speed: 1.0,
          onSelected: (s) => log('QuarkPlaybackSpeedMenu.onSelected($s)'),
        ),
        QuarkPlaybackSpeedMenu(
          speed: 1.5,
          onSelected: (s) => log('QuarkPlaybackSpeedMenu.onSelected($s)'),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkPasswordField',
    group: 'Core',
    build: (context, log) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkPasswordField(
          key: const ValueKey('sign_in_password'),
          labelText: 'Password',
          helperText: 'At least 8 characters',
          showLockIcon: true,
          onChanged: (_) => log('QuarkPasswordField.onChanged'),
          onSubmitted: (_) => log('QuarkPasswordField.onSubmitted'),
        ),
        QuarkPasswordField(
          key: const ValueKey('vault_entry_password'),
          labelText: 'Password',
          visibilityKey: const ValueKey('vault_entry_reveal'),
          trailingBuilder: (context, reveal) => IconButton(
            key: const ValueKey('vault_entry_generate'),
            icon: const Icon(QuarkIcons.casino),
            tooltip: 'Generate password',
            onPressed: () {
              log('QuarkPasswordField.trailingBuilder (generate)');
              reveal();
            },
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkSearchField',
    group: 'Core',
    build: (context, log) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QuarkSearchField(
          key: const ValueKey('docs_search'),
          hintText: 'Search docs…',
          onChanged: (text) => log('QuarkSearchField.onChanged($text)'),
          onDismiss: () => log('QuarkSearchField.onDismiss (clear)'),
          dismissKey: const ValueKey('docs_search_clear'),
        ),
        QuarkSearchField(
          key: const ValueKey('photos_search_field'),
          hintText: 'Search photos by name…',
          onChanged: (text) => log('QuarkSearchField.onChanged($text)'),
          onDismiss: () => log('QuarkSearchField.onDismiss (close)'),
          dismissTooltip: 'Close search',
          dismissKey: const ValueKey('photos_search_close'),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'ShareLinksCard',
    group: 'Sharing',
    build: (context, log) => SizedBox(
      width: 480,
      child: ShareLinksCard(
        links: const [
          ShareLinkItem(
            id: 1,
            url: 'https://quark.local/s/abc123',
            name: 'Summer Photos',
            location: 'users/ada/Summer Photos',
            isDir: true,
            expiryText: 'Expires in 6 days',
            accessCount: 3,
          ),
          ShareLinkItem(
            id: 2,
            url: 'https://quark.local/s/def456',
            name: 'recipes.pdf',
            location: 'users/ada/recipes.pdf',
            hasPassword: true,
            expiryText: 'Expired',
            isExpired: true,
            accessCount: 1,
          ),
        ],
        onCopy: (url) async => log('ShareLinksCard.onCopy($url)'),
        onExtend: (id, expiry) =>
            log('ShareLinksCard.onExtend($id, ${expiry.name})'),
        onRevoke: (id) => log('ShareLinksCard.onRevoke($id)'),
        onRefresh: () => log('ShareLinksCard.onRefresh'),
      ),
    ),
  ),

  GalleryEntry(
    name: 'QuickShareSheet',
    group: 'Sharing',
    build: (context, log) {
      const maya = PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'maya');
      return Wrap(
        spacing: 24,
        runSpacing: 24,
        children: [
          SizedBox(
            width: 420,
            child: QuickShareSheet(
              people: const [
                PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'sam'),
                maya,
                PrincipalItem(kind: PrincipalKind.user, id: 3, name: 'leo'),
                PrincipalItem(
                  kind: PrincipalKind.group,
                  id: 1,
                  name: 'everyone',
                  isBuiltin: true,
                ),
              ],
              sharedKeys: const {'user_2'},
              justShared: maya,
              onShare: (person) =>
                  log('QuickShareSheet.onShare(${person.keySuffix})'),
              onUndo: () => log('QuickShareSheet.onUndo'),
              onSend: (origin) => log('QuickShareSheet.onSend'),
              sendNote: 'May include where it was taken',
              onManage: () => log('QuickShareSheet.onManage'),
            ),
          ),
          // A big file on its way.
          SizedBox(
            width: 420,
            child: QuickShareSheet(
              onSend: (origin) => log('QuickShareSheet.onSend'),
              isSending: true,
              sendProgress: 0.42,
              onCancelSend: () => log('QuickShareSheet.onCancelSend'),
            ),
          ),
        ],
      );
    },
  ),
  GalleryEntry(
    name: 'ShareSheet',
    group: 'Sharing',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        SizedBox(
          width: 420,
          height: 560,
          child: QuarkSheet(
            title: 'Share Recipes',
            onClose: () => log('QuarkSheet.onClose'),
            child: ShareSheet(
              grants: const [
                GrantItem(
                  principal: PrincipalItem(
                    kind: PrincipalKind.group,
                    id: 1,
                    name: 'everyone',
                    isBuiltin: true,
                  ),
                  level: AccessLevel.read,
                ),
                GrantItem(
                  principal: PrincipalItem(
                    kind: PrincipalKind.user,
                    id: 1,
                    name: 'ada',
                  ),
                  level: AccessLevel.owner,
                ),
                GrantItem(
                  principal: PrincipalItem(
                    kind: PrincipalKind.user,
                    id: 2,
                    name: 'bob',
                  ),
                  level: AccessLevel.write,
                ),
                GrantItem(
                  principal: PrincipalItem(
                    kind: PrincipalKind.group,
                    id: 2,
                    name: 'Family',
                  ),
                  level: AccessLevel.write,
                  inheritedFrom: 'Shared',
                ),
              ],
              principals: const [
                PrincipalItem(
                  kind: PrincipalKind.group,
                  id: 1,
                  name: 'everyone',
                  isBuiltin: true,
                ),
                PrincipalItem(kind: PrincipalKind.group, id: 2, name: 'Family'),
                PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada'),
                PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'bob'),
                PrincipalItem(kind: PrincipalKind.user, id: 3, name: 'cy'),
              ],
              canManage: true,
              canGrantOwner: true,
              lockedKeys: const {'user_1'},
              onAdd: (principal, level) => log(
                'ShareSheet.onAdd(${principal.keySuffix}, ${level.name})',
              ),
              onSetLevel: (principal, level) => log(
                'ShareSheet.onSetLevel(${principal.keySuffix}, ${level.name})',
              ),
              onRevoke: (principal) =>
                  log('ShareSheet.onRevoke(${principal.keySuffix})'),
              siteUrl: 'https://quark.local/sites/recipes/',
              onSetPublished: (published) =>
                  log('ShareSheet.onSetPublished($published)'),
              onCopySite: (url) async => log('ShareSheet.onCopySite($url)'),
            ),
          ),
        ),
        SizedBox(
          width: 420,
          height: 560,
          child: QuarkSheet(
            title: 'Share #design',
            onClose: () => log('QuarkSheet.onClose'),
            child: ShareSheet(
              grants: [
                GrantItem(
                  principal: const PrincipalItem(
                    kind: PrincipalKind.group,
                    id: 1,
                    name: 'everyone',
                    isBuiltin: true,
                  ),
                  permissions: ChatPermissionPreset.member.permissions,
                ),
                const GrantItem(
                  principal: PrincipalItem(
                    kind: PrincipalKind.user,
                    id: 2,
                    name: 'bob',
                  ),
                  permissions: {ChatPermission.manageMembers},
                ),
              ],
              principals: const [
                PrincipalItem(kind: PrincipalKind.group, id: 2, name: 'Family'),
                PrincipalItem(kind: PrincipalKind.user, id: 3, name: 'cy'),
              ],
              canManage: true,
              heldPermissions: ChatPermissionPreset.moderator.permissions,
              onAddPermissions: (principal, set) => log(
                'ShareSheet.onAddPermissions(${principal.keySuffix}, '
                '${ChatPermissionPreset.labelOf(set)})',
              ),
              onSetPermissions: (principal, set) => log(
                'ShareSheet.onSetPermissions(${principal.keySuffix}, '
                '${ChatPermissionPreset.labelOf(set)})',
              ),
              onRevoke: (principal) =>
                  log('ShareSheet.onRevoke(${principal.keySuffix})'),
            ),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'QuarkWorkbookView',
    group: 'Sheets',
    build: (context, log) {
      final tokens = QuarkTokens.of(context);
      const tabs = ['Budget', 'Expenses', 'Summary'];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          SizedBox(
            height: 260,
            child: QuarkWorkbookView(
              tabNames: tabs,
              selectedIndex: 0,
              onSelectTab: (index) =>
                  log('QuarkWorkbookView.onSelectTab($index)'),
              sheetBuilder: (context, index) => Container(
                color: tokens.card,
                alignment: Alignment.center,
                child: Text(
                  'Sheet preview: ${tabs[index]}',
                  style: TextStyle(color: tokens.foreground),
                ),
              ),
            ),
          ),
          SizedBox(
            height: 220,
            child: QuarkWorkbookView(
              tabNames: const [],
              selectedIndex: 0,
              error: 'This file is damaged or not a spreadsheet.',
              onRetry: () => log('QuarkWorkbookView.onRetry'),
              sheetBuilder: (_, _) => const SizedBox.shrink(),
            ),
          ),
          SizedBox(
            height: 160,
            child: QuarkWorkbookView(
              tabNames: const [],
              selectedIndex: 0,
              isLoading: true,
              sheetBuilder: (_, _) => const SizedBox.shrink(),
            ),
          ),
        ],
      );
    },
  ),

  GalleryEntry(
    name: 'SheetTabStrip',
    group: 'Sheets',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetTabStrip(
          tabNames: const [
            'Sheet 1',
            'Budget',
            'A very long quarterly summary',
          ],
          selectedIndex: 1,
          onSelect: (index) => log('SheetTabStrip.onSelect($index)'),
          onAdd: () => log('SheetTabStrip.onAdd'),
          onRename: (index) => log('SheetTabStrip.onRename($index)'),
          onDuplicate: (index) => log('SheetTabStrip.onDuplicate($index)'),
          onMoveLeft: (index) => log('SheetTabStrip.onMoveLeft($index)'),
          onMoveRight: (index) => log('SheetTabStrip.onMoveRight($index)'),
          onDelete: (index) => log('SheetTabStrip.onDelete($index)'),
        ),
        const SizedBox(height: 16),
        // On a phone the tabs are chips, the add button follows them, and a
        // long press opens a tab's menu.
        SizedBox(
          width: 360,
          child: SheetTabStrip(
            tabNames: const ['Sheet 1', 'Budget', 'Notes'],
            selectedIndex: 0,
            onSelect: (index) => log('SheetTabStrip.onSelect($index)'),
            onAdd: () => log('SheetTabStrip.onAdd'),
            onRename: (index) => log('SheetTabStrip.onRename($index)'),
            onDuplicate: (index) => log('SheetTabStrip.onDuplicate($index)'),
            onMoveLeft: (index) => log('SheetTabStrip.onMoveLeft($index)'),
            onMoveRight: (index) => log('SheetTabStrip.onMoveRight($index)'),
            onDelete: (index) => log('SheetTabStrip.onDelete($index)'),
          ),
        ),
        const SizedBox(height: 16),
        // A 64-sheet workbook with the last sheet selected, scrolled into view.
        SheetTabStrip(
          tabNames: [for (var i = 1; i <= 64; i++) 'Sheet $i'],
          selectedIndex: 63,
          onSelect: (index) => log('SheetTabStrip.onSelect($index)'),
          onAdd: () => log('SheetTabStrip.onAdd'),
          onRename: (index) => log('SheetTabStrip.onRename($index)'),
          onDuplicate: (index) => log('SheetTabStrip.onDuplicate($index)'),
          onMoveLeft: (index) => log('SheetTabStrip.onMoveLeft($index)'),
          onMoveRight: (index) => log('SheetTabStrip.onMoveRight($index)'),
          onDelete: (index) => log('SheetTabStrip.onDelete($index)'),
        ),
        const SizedBox(height: 16),
        // Read-only, as a saved version's preview shows it: no add button
        // and no menus; a tap only selects.
        SheetTabStrip.readOnly(
          tabNames: const ['Sheet 1', 'Budget', 'Notes'],
          selectedIndex: 1,
          onSelect: (index) => log('SheetTabStrip.onSelect($index)'),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'TranscodeDialog',
    group: 'Video',
    build: (context, log) => TranscodeDialog(
      formats: const [
        TranscodeFormatOption(format: 'mp4', label: 'MP4'),
        TranscodeFormatOption(
          format: 'mkv',
          label: 'MKV',
          dropWarning: "This version won't keep the subtitles and chapters.",
          keptSummary: 'It keeps the picture and sound as they are.',
          drops: [
            TranscodeDropItem(
              kind: 'subtitles',
              summary: '2 subtitle tracks',
              count: 2,
              labels: ['English', 'Spanish'],
            ),
            TranscodeDropItem(
              kind: 'chapters',
              summary: '5 chapters',
              count: 5,
            ),
          ],
        ),
        TranscodeFormatOption(format: 'm4v', label: 'M4V'),
        TranscodeFormatOption(format: '3gp', label: '3GP'),
        TranscodeFormatOption(
          format: 'ts',
          label: 'TS',
          dropWarning: "This version won't keep the video rotation.",
          keptSummary: 'It keeps the picture and sound as they are.',
          drops: [
            TranscodeDropItem(kind: 'rotation', summary: 'video rotation'),
          ],
        ),
      ],
      sourceFormat: 'mp4',
      onConvert: (format) => log('TranscodeDialog.onConvert($format)'),
      onCancel: () => log('TranscodeDialog.onCancel'),
      onRetry: () => log('TranscodeDialog.onRetry'),
    ),
  ),

  GalleryEntry(
    name: 'TranscodeDropWarning',
    group: 'Video',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const TranscodeDropWarning(
          warning: "This version won't keep the subtitles.",
          keptSummary: 'It keeps the picture and sound as they are.',
          drops: [
            TranscodeDropItem(
              kind: 'subtitles',
              summary: 'subtitles',
              count: 1,
            ),
          ],
        ),
        SizedBox(height: QuarkTokens.of(context).spacingMd),
        const TranscodeDropWarning(
          warning:
              "This version won't keep the 2 subtitle tracks, chapters, and "
              'video rotation.',
          keptSummary: 'It keeps the picture and sound as they are.',
          drops: [
            TranscodeDropItem(
              kind: 'subtitles',
              summary: '2 subtitle tracks',
              count: 2,
              labels: ['English', 'Spanish'],
            ),
            TranscodeDropItem(
              kind: 'chapters',
              summary: '8 chapters',
              count: 8,
            ),
            TranscodeDropItem(kind: 'rotation', summary: 'video rotation'),
          ],
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'ContinueWatchingRow',
    group: 'Video',
    build: (context, log) => ContinueWatchingRow(
      items: const [
        ContinueWatchingItem(
          id: 'Movies/Heist.mp4',
          title: 'Heist.mp4',
          subtitle: 'Movies',
          position: Duration(minutes: 41),
          duration: Duration(minutes: 118),
        ),
        ContinueWatchingItem(
          id: 'Shows/Harbor/Harbor S01E03.mkv',
          title: 'Harbor S01E03.mkv',
          subtitle: 'Shows/Harbor',
          position: Duration(minutes: 38, seconds: 30),
          duration: Duration(minutes: 42),
        ),
        // A player that never reported the length.
        ContinueWatchingItem(
          id: 'Home videos/Beach day with a long name.mov',
          title: 'Beach day with a long name.mov',
          position: Duration(minutes: 3, seconds: 4),
        ),
      ],
      onOpen: (item) => log('ContinueWatchingRow.onOpen(${item.id})'),
    ),
  ),

  GalleryEntry(
    name: 'TheaterPosterTile',
    group: 'Video',
    build: (context, log) => Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final item in const [
          TheaterTileItem(
            id: 'heist',
            title: 'Heist',
            subtitle: '2019',
            watched: true,
          ),
          TheaterTileItem(
            id: 'arrival',
            title: 'Arrival',
            subtitle: '2016',
            progress: 29 / 116,
          ),
          TheaterTileItem(
            id: 'long',
            title: 'A film whose title is far too long for one poster',
          ),
        ])
          SizedBox(
            width: 160,
            child: TheaterPosterTile(
              item: item,
              onTap: () => log('TheaterPosterTile.onTap(${item.id})'),
            ),
          ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'TheaterGrid',
    group: 'Video',
    build: (context, log) => SizedBox(
      height: 520,
      child: TheaterGrid(
        header: ContinueWatchingRow(
          items: const [
            ContinueWatchingItem(
              id: 'Movies/Arrival (2016).mp4',
              title: 'Arrival (2016).mp4',
              subtitle: 'Movies',
              position: Duration(minutes: 29),
              duration: Duration(minutes: 116),
            ),
          ],
          onOpen: (item) => log('ContinueWatchingRow.onOpen(${item.id})'),
        ),
        items: const [
          TheaterTileItem(
            id: 'arrival',
            title: 'Arrival',
            subtitle: '2016',
            progress: 29 / 116,
          ),
          TheaterTileItem(
            id: 'heist',
            title: 'Heist',
            subtitle: '2019',
            watched: true,
          ),
          TheaterTileItem(id: 'matrix', title: 'The Matrix', subtitle: '1999'),
          TheaterTileItem(id: 'harbor', title: 'Harbor', subtitle: '2 seasons'),
        ],
        emptyHeadline: 'No films yet',
        emptySubtext: 'Put videos in a folder named Movies.',
        onOpen: (item) => log('TheaterGrid.onOpen(${item.id})'),
      ),
    ),
  ),

  GalleryEntry(
    name: 'TheaterSeasonList',
    group: 'Video',
    build: (context, log) => SizedBox(
      height: 480,
      child: TheaterSeasonList(
        seasons: const [
          TheaterSeasonItem(
            number: 1,
            episodes: [
              TheaterEpisodeItem(
                id: 's1e1',
                name: 'Harbor S01E01.mkv',
                number: 1,
                title: 'Pilot',
                watched: true,
              ),
              TheaterEpisodeItem(
                id: 's1e2',
                name: 'Harbor S01E02.mkv',
                number: 2,
                title: 'Low Tide',
                progress: 20 / 41,
              ),
              TheaterEpisodeItem(
                id: 's1e3',
                name: 'Harbor S01E03.mkv',
                number: 3,
              ),
            ],
          ),
          TheaterSeasonItem(
            number: 0,
            episodes: [
              TheaterEpisodeItem(
                id: 's0e1',
                name: 'Harbor S00E01.mkv',
                number: 1,
                title: 'Behind the Harbor',
              ),
            ],
          ),
        ],
        onOpen: (episode) => log('TheaterSeasonList.onOpen(${episode.id})'),
      ),
    ),
  ),

  GalleryEntry(
    name: 'TrimBar',
    group: 'Video',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        // On a page, as the audio player shows it: the theme's foreground.
        TrimBar(
          start: 0.15,
          end: 0.7,
          position: 0.4,
          duration: const Duration(minutes: 2, seconds: 48),
          onStartChanged: (v) => log('TrimBar.onStartChanged($v)'),
          onEndChanged: (v) => log('TrimBar.onEndChanged($v)'),
        ),
        // Over a video's dark scrim, as the video viewer shows it.
        ColoredBox(
          color: const Color(0xFF000000),
          child: TrimBar(
            start: 0.3,
            end: 0.6,
            position: 0.3,
            duration: const Duration(hours: 1, minutes: 12),
            foreground: const Color(0xFFFFFFFF),
            onStartChanged: (v) => log('TrimBar.onStartChanged($v) (video)'),
            onEndChanged: (v) => log('TrimBar.onEndChanged($v) (video)'),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'TrimProgress',
    group: 'Video',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        // Queued, before the save has started.
        TrimProgress(
          progress: null,
          onCancel: () => log('TrimProgress.onCancel (queued)'),
        ),
        TrimProgress(
          progress: 0.42,
          onCancel: () => log('TrimProgress.onCancel'),
        ),
        // A cancel already on its way.
        const TrimProgress(progress: 0.87, onCancel: null),
        // Reduced motion: the queued loader pulses instead of spinning.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: TrimProgress(
            progress: null,
            onCancel: () => log('TrimProgress.onCancel (reduced motion)'),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'VideoEditedFrame',
    group: 'Video',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 16,
      children: [
        SizedBox(
          height: 160,
          child: VideoEditedFrame(
            aspectRatio: 16 / 9,
            edits: const VideoPlaybackEdits(
              crop: VideoCropRect(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9),
              color: VideoColorValues(exposure: 0.2, warmth: 0.25),
            ),
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [Color(0xFF1D4ED8), Color(0xFFF59E0B)],
                ),
              ),
              child: Center(
                child: Text('Video', style: TextStyle(color: Colors.white)),
              ),
            ),
          ),
        ),
        SizedBox(
          height: 160,
          child: VideoEditedFrame(
            aspectRatio: 16 / 9,
            showOriginal: true,
            edits: const VideoPlaybackEdits(
              rotation: 90,
              flipHorizontal: true,
              color: VideoColorValues(saturation: -1),
            ),
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [Color(0xFF1D4ED8), Color(0xFFF59E0B)],
                ),
              ),
              child: Center(
                child: Text('Original', style: TextStyle(color: Colors.white)),
              ),
            ),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'VideoCropOverlay',
    group: 'Video',
    build: (context, log) => SizedBox(
      width: 320,
      height: 180,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFF0F766E), Color(0xFF334155)],
              ),
            ),
          ),
          VideoCropOverlay(
            crop: const VideoCropRect(
              left: 0.15,
              top: 0.1,
              right: 0.85,
              bottom: 0.9,
            ),
            sourceAspectRatio: 16 / 9,
            aspect: VideoCropAspect.free,
            onChanged: (next) =>
                log('VideoCropOverlay.onChanged(${next.toJson()})'),
          ),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'VideoEditControls',
    group: 'Video',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 16,
      children: [
        for (final tool in VideoEditTool.values)
          VideoEditControls(
            tool: tool,
            turnDegrees: 90,
            edits: const VideoPlaybackEdits(
              flipHorizontal: true,
              crop: VideoCropRect(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9),
              color: VideoColorValues(exposure: 0.25, warmth: -0.15),
            ),
            cropAspect: VideoCropAspect.sixteenNine,
            canBakeRotation: true,
            onToolChanged: (t) => log('VideoEditControls.onToolChanged($t)'),
            onTurnLeft: () => log('VideoEditControls.onTurnLeft'),
            onTurnRight: () => log('VideoEditControls.onTurnRight'),
            onToggleFlipHorizontal: () =>
                log('VideoEditControls.onToggleFlipHorizontal'),
            onToggleFlipVertical: () =>
                log('VideoEditControls.onToggleFlipVertical'),
            onResetRotate: () => log('VideoEditControls.onResetRotate'),
            onCropAspectChanged: (a) =>
                log('VideoEditControls.onCropAspectChanged($a)'),
            onResetCrop: () => log('VideoEditControls.onResetCrop'),
            onColorChanged: (c) =>
                log('VideoEditControls.onColorChanged(${c.toJson()})'),
            onResetColor: () => log('VideoEditControls.onResetColor'),
          ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'SubtitleOverlay',
    group: 'Video',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 16,
      children: [
        for (final appearance in const [
          SubtitleAppearance(),
          SubtitleAppearance(
            size: SubtitleSize.large,
            color: SubtitleColor.yellow,
            edge: SubtitleEdge.box,
          ),
        ])
          SizedBox(
            height: 180,
            child: ColoredBox(
              color: const Color(0xFF334455),
              child: SubtitleOverlay(
                cues: const [
                  SubtitleCue(
                    start: Duration.zero,
                    end: Duration(seconds: 5),
                    text:
                        'Where did you leave the keys?\nOn the hook, as always.',
                  ),
                ],
                position: const Duration(seconds: 1),
                appearance: appearance,
              ),
            ),
          ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'SubtitleSettingsPanel',
    group: 'Video',
    build: (context, log) {
      String? selected = 'en';
      var appearance = const SubtitleAppearance();
      return StatefulBuilder(
        builder: (context, setState) => SizedBox(
          height: 560,
          child: SubtitleSettingsPanel(
            tracks: const [
              SubtitleTrackOption(id: 'en', label: 'English'),
              SubtitleTrackOption(
                id: 'en-forced',
                label: 'English',
                detail: 'Forced · Heist.forced.en.srt',
              ),
              SubtitleTrackOption(
                id: 'pt-br',
                label: 'Portuguese (BR)',
                detail: 'Heist.pt-BR.ass',
              ),
              SubtitleTrackOption(
                id: 'embedded-fr',
                label: 'French',
                detail: 'In video',
              ),
              SubtitleTrackOption(
                id: 'embedded-pgs',
                label: 'Japanese',
                detail: 'In video',
                unavailableReason:
                    "Not available — stored as pictures and can't be shown here.",
              ),
            ],
            selectedId: selected,
            appearance: appearance,
            onTrackSelected: (id) {
              log('SubtitleSettingsPanel.onTrackSelected($id)');
              setState(() => selected = id);
            },
            onAppearanceChanged: (value) {
              log(
                'SubtitleSettingsPanel.onAppearanceChanged('
                '${value.size.name}, ${value.color.name}, ${value.edge.name})',
              );
              setState(() => appearance = value);
            },
          ),
        ),
      );
    },
  ),

  GalleryEntry(
    name: 'ChapterMarkers',
    group: 'Video',
    build: (context, log) => SizedBox(
      height: 24,
      child: Stack(
        children: [
          const Positioned.fill(
            child: Center(
              child: LinearProgressIndicator(value: 0.4, minHeight: 4),
            ),
          ),
          const Positioned.fill(
            child: ChapterMarkers(
              chapters: [
                ChapterItem(start: Duration.zero, title: 'Opening'),
                ChapterItem(start: Duration(minutes: 12), title: 'The Plan'),
                ChapterItem(start: Duration(minutes: 41), title: 'The Heist'),
                ChapterItem(start: Duration(minutes: 77), title: 'Getaway'),
              ],
              duration: Duration(minutes: 96),
            ),
          ),
        ],
      ),
    ),
  ),

  GalleryEntry(
    name: 'ChapterList',
    group: 'Video',
    build: (context, log) {
      const chapters = [
        ChapterItem(start: Duration.zero, title: 'Opening'),
        ChapterItem(start: Duration(minutes: 12), title: 'The Plan'),
        ChapterItem(start: Duration(minutes: 41)),
        ChapterItem(start: Duration(minutes: 77), title: 'Getaway'),
      ];
      var position = const Duration(minutes: 20);
      return StatefulBuilder(
        builder: (context, setState) => SizedBox(
          height: 360,
          child: ChapterList(
            chapters: chapters,
            position: position,
            onSelected: (index) {
              log('ChapterList.onSelected($index)');
              setState(() => position = chapters[index].start);
            },
          ),
        ),
      );
    },
  ),

  GalleryEntry(
    name: 'QuarkFloatingWindow',
    group: 'Video',
    build: (context, log) => SizedBox(
      height: 480,
      child: QuarkFloatingWindow(
        title: 'Harbor walk.mp4',
        isPlaying: true,
        onPlayPause: () => log('QuarkFloatingWindow.onPlayPause'),
        onExpand: () => log('QuarkFloatingWindow.onExpand'),
        onClose: () => log('QuarkFloatingWindow.onClose'),
        child: ColoredBox(
          color: QuarkTokens.of(context).background,
          child: const Center(child: Text('Picture')),
        ),
      ),
    ),
  ),

  GalleryEntry(
    name: 'UpNextCard',
    group: 'Video',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        UpNextCard(
          title: 'Night Shift · S1 · E3',
          subtitle: 'The Return',
          remaining: const Duration(seconds: 7),
          countdown: const Duration(seconds: 10),
          onPlayNow: () => log('UpNextCard.onPlayNow'),
          onCancel: () => log('UpNextCard.onCancel'),
        ),
        // Reduced motion: the bar steps with each second instead of
        // gliding.
        MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: UpNextCard(
            title: 'Night Shift · S2 · E1',
            remaining: const Duration(seconds: 3),
            countdown: const Duration(seconds: 10),
            onPlayNow: () => log('UpNextCard.onPlayNow (reduced motion)'),
            onCancel: () => log('UpNextCard.onCancel (reduced motion)'),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'VaultBiometricPrompt',
    group: 'Vault',
    build: (context, log) => SizedBox(
      height: 360,
      child: VaultBiometricPrompt(
        onUnlock: () => log('VaultBiometricPrompt.onUnlock'),
        onUsePassword: () => log('VaultBiometricPrompt.onUsePassword'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'VaultBiometricOfferBanner',
    group: 'Vault',
    build: (context, log) => VaultBiometricOfferBanner(
      onEnable: () => log('VaultBiometricOfferBanner.onEnable'),
      onDismiss: () => log('VaultBiometricOfferBanner.onDismiss'),
    ),
  ),
  GalleryEntry(
    name: 'VaultIntegrityBanner',
    group: 'Vault',
    build: (context, log) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        VaultIntegrityBanner(
          headline: 'Your vault looks older than it was',
          message:
              'Your vault looks older than it was. Only continue if you '
              'restored it yourself. The entries shown here are from '
              '2026-12-15.',
          severity: VaultIntegrityBannerSeverity.warning,
          primaryActionLabel: 'Keep this version',
          onPrimaryAction: () =>
              log('VaultIntegrityBanner(rollback).onPrimaryAction'),
          secondaryActionLabel: 'Refresh',
          onSecondaryAction: () =>
              log('VaultIntegrityBanner(rollback).onSecondaryAction'),
        ),
        const SizedBox(height: 12),
        VaultIntegrityBanner(
          keyPrefix: 'vault_integrity_tampered_demo',
          headline: "Some entries in your vault don't match what was saved",
          message:
              '2 saved entries are missing and 1 looks different from what '
              'was saved.',
          severity: VaultIntegrityBannerSeverity.destructive,
          primaryActionLabel: 'Keep this version',
          onPrimaryAction: () =>
              log('VaultIntegrityBanner(tampered).onPrimaryAction'),
          secondaryActionLabel: 'Refresh',
          onSecondaryAction: () =>
              log('VaultIntegrityBanner(tampered).onSecondaryAction'),
        ),
        const SizedBox(height: 12),
        const VaultIntegrityBanner(
          keyPrefix: 'vault_integrity_unopenable_demo',
          headline: "2 items couldn't be opened",
          message:
              'Your other entries are still available to view, copy, and '
              'export.',
          severity: VaultIntegrityBannerSeverity.info,
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'VaultPasswordForm',
    group: 'Vault',
    build: (context, log) => SizedBox(
      height: 560,
      child: VaultPasswordForm(
        title: 'Your vault is locked',
        message:
            'Enter your Quark password, the one you sign in to Quark with.',
        submitLabel: 'Unlock',
        error: "That Quark password doesn't unlock your vault.",
        secondaryLabel: 'Start over',
        onSecondary: () => log('VaultPasswordForm.onSecondary'),
        onSubmit: (password, _, [_ = '']) =>
            log('VaultPasswordForm.onSubmit(${password.length} chars)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'VaultEntryList',
    group: 'Vault',
    build: (context, log) => SizedBox(
      height: 420,
      child: VaultEntryList(
        entries: const [
          VaultEntryItem(
            id: 1,
            name: 'GitHub',
            subtitle: 'github.com · grace',
            hasPasskey: true,
          ),
          VaultEntryItem(id: 2, name: 'Bank', subtitle: 'bank.example'),
          VaultEntryItem(id: 3, name: 'Wi-Fi'),
        ],
        folders: const [
          VaultFolderItem(id: 10, name: 'Work'),
          VaultFolderItem(id: 11, name: 'Home'),
        ],
        onSearchChanged: (text) => log('VaultEntryList.onSearchChanged($text)'),
        selectedFolderId: 10,
        onFolderSelected: (id) => log('VaultEntryList.onFolderSelected($id)'),
        onDeleteFolder: (id) => log('VaultEntryList.onDeleteFolder($id)'),
        onTapEntry: (id) => log('VaultEntryList.onTapEntry($id)'),
        onEntryAction: (id, action) =>
            log('VaultEntryList.onEntryAction($id, ${action.name})'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'VaultEntryDetails',
    group: 'Vault',
    build: (context, log) => VaultEntryDetails(
      entry: const VaultEntryDraft(
        name: 'GitHub',
        url: 'https://github.com/login',
        username: 'grace',
        password: 'correct horse battery staple',
        notes: 'Recovery codes are in the safe.',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        passkey: VaultPasskeyInfo(
          rpId: 'github.com',
          rpName: 'GitHub',
          userName: 'grace',
          userDisplayName: 'Grace Hopper',
          algorithmLabel: 'ES256',
          createdAt: '2026-04-01',
          synced: true,
        ),
      ),
      folderName: 'Work',
      showPassword: false,
      onToggleShowPassword: () => log('VaultEntryDetails.onToggleShowPassword'),
      onCopy: (label, _) => log('VaultEntryDetails.onCopy($label)'),
    ),
  ),
  GalleryEntry(
    name: 'VaultEntryForm',
    group: 'Vault',
    build: (context, log) => SizedBox(
      height: 640,
      child: VaultEntryForm(
        initial: const VaultEntryDraft(name: 'GitHub', username: 'grace'),
        folders: const [VaultFolderItem(id: 10, name: 'Work')],
        onGeneratePassword: () {
          log('VaultEntryForm.onGeneratePassword');
          return 'x7#Lq9!vR2mZ@p4W';
        },
        onSave: (draft) => log('VaultEntryForm.onSave(${draft.name})'),
      ),
    ),
  ),

  GalleryEntry(
    name: 'CalendarEmptyNotice',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        CalendarEmptyNotice(
          headline: 'Nothing planned this month',
          buttonKey: const ValueKey('calendar_month_add'),
          onAdd: () => log('CalendarEmptyNotice.onAdd (month)'),
        ),
        CalendarEmptyNotice(
          headline: 'Free day',
          subtext: 'Nothing scheduled',
          buttonKey: const ValueKey('calendar_day_add'),
          onAdd: () => log('CalendarEmptyNotice.onAdd (day)'),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarEventChip',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 16,
      children: [
        for (final dense in const [false, true])
          SizedBox(
            width: dense ? 64 : 200,
            child: Column(
              spacing: 2,
              children: [
                for (final item in galleryEvents.where(
                  (e) => CalendarDates.isSameDay(e.start, galleryToday),
                ))
                  CalendarEventChip(
                    item: item,
                    dense: dense,
                    onTap: () => log('CalendarEventChip tapped: ${item.title}'),
                  ),
              ],
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarEventPhotoStrip',
    group: 'Calendar',
    build: (context, log) => Padding(
      padding: const EdgeInsets.all(16),
      child: CalendarEventPhotoStrip(
        photos: const [
          PhotoItem(id: 'stage', name: 'stage.jpg'),
          PhotoItem(id: 'bow', name: 'bow.jpg'),
          PhotoItem(id: 'flowers', name: 'flowers.jpg'),
          PhotoItem(id: 'family', name: 'family.jpg'),
        ],
        total: 23,
        thumbnailBuilder: (context, photo) => ColoredBox(
          color: QuarkTokens.of(context).border,
          child: Center(
            child: Text(photo.name, style: const TextStyle(fontSize: 10)),
          ),
        ),
        onOpen: (photo) => log('CalendarEventPhotoStrip.onOpen(${photo.id})'),
        onSeeAll: () => log('CalendarEventPhotoStrip.onSeeAll()'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarEventDetails',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        FramedViewport(
          width: 480,
          height: 560,
          child: Material(
            child: CalendarEventDetails(
              event: CalendarEventItem(
                eventId: 7,
                title: 'Dentist appointment',
                start: galleryToday.add(const Duration(days: 1, hours: 15)),
                end: galleryToday.add(const Duration(days: 1, hours: 16)),
                colorIndex: 1,
                location: '123 Oak St, Suite 200',
                repeat: CalendarRepeat.monthly,
                reminderMinutes: 60,
                people: const ['maya', 'sam'],
              ),
              today: galleryToday,
              notes:
                  'Bring insurance card. Portal: https://clinic.example.com or '
                  'call (555) 234-5678.',
              owner: 'maya',
              onEdit: () => log('CalendarEventDetails.onEdit'),
              onCopy: () => log('CalendarEventDetails.onCopy'),
              onDelete: () => log('CalendarEventDetails.onDelete'),
              onClose: () => log('CalendarEventDetails.onClose'),
              onOpenPlace: (place) =>
                  log('CalendarEventDetails.onOpenPlace $place'),
              onOpenLink: (uri) => log('CalendarEventDetails.onOpenLink $uri'),
              onCallPhone: (phone) =>
                  log('CalendarEventDetails.onCallPhone $phone'),
            ),
          ),
        ),
        FramedViewport(
          width: 360,
          height: 520,
          child: Material(
            child: CalendarEventDetails(
              event: CalendarEventItem(
                eventId: 8,
                title: 'Winter break',
                start: galleryToday.add(const Duration(days: 5)),
                end: galleryToday.add(const Duration(days: 9)),
                allDay: true,
                colorIndex: null,
                reminderMinutes: 900,
                household: true,
              ),
              today: galleryToday,
              owner: 'sam',
              onEdit: () => log('CalendarEventDetails.onEdit'),
              onCopy: () => log('CalendarEventDetails.onCopy'),
              onDelete: () => log('CalendarEventDetails.onDelete'),
              onClose: () => log('CalendarEventDetails.onClose'),
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarEventEditor',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        FramedViewport(
          width: 480,
          height: 700,
          child: Material(
            child: CalendarEventEditorDemo(
              initial: CalendarEventDraft(
                title: 'Vet — Biscuit',
                start: DateTime(2026, 9, 29, 16),
                end: DateTime(2026, 9, 29, 16, 45),
                reminderMinutes: 30,
                colorIndex: 2,
                location: 'Riverside Vet Clinic',
                notes: 'Bring the vaccination card.',
                people: const ['maya', 'sam'],
              ),
              log: log,
            ),
          ),
        ),
        FramedViewport(
          width: 390,
          height: 760,
          child: Material(
            child: CalendarEventEditorDemo(
              initial: CalendarEventDraft.at(DateTime(2026, 9, 17, 16))
                  .copyWith(
                    title: 'Piano lesson',
                    repeat: CalendarRepeat.weekly,
                    repeatInterval: 2,
                    repeatWeekdays: const [DateTime.tuesday, DateTime.thursday],
                    reminderMinutes: 15,
                    people: const ['robin'],
                  ),
              isNew: true,
              log: log,
            ),
          ),
        ),
        FramedViewport(
          width: 480,
          height: 700,
          child: Material(
            child: CalendarEventEditorDemo(
              initial: CalendarEventDraft.at(DateTime(2026, 9, 29, 12))
                  .copyWith(
                    title: 'Surprise party planning',
                    people: const ['maya'],
                    isPrivate: true,
                  ),
              log: log,
            ),
          ),
        ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarLinkPanel',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        for (final (enabled, url, changed, lastRead) in const [
          (false, null, false, null),
          (
            true,
            'https://quark.local/api/v1/calendar/ical?calendarKey=AbCdEfGh.IjKl',
            true,
            'Never used',
          ),
          (true, null, false, 'Last read 2 hours ago'),
        ])
          SizedBox(
            width: 360,
            child: CalendarLinkPanel(
              enabled: enabled,
              url: url,
              changed: changed,
              lastRead: lastRead,
              onGetLink: () => log('CalendarLinkPanel.onGetLink'),
              onMakeNewLink: () => log('CalendarLinkPanel.onMakeNewLink'),
              onTurnOff: () => log('CalendarLinkPanel.onTurnOff'),
              onCopy: (text) async => log('CalendarLinkPanel.onCopy: $text'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarFollowForm',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 420,
      child: Column(
        spacing: 24,
        children: [
          CalendarFollowForm(
            onSubmit: (link, name) => log('onSubmit $link "$name"'),
          ),
          CalendarFollowForm(
            isSubmitting: true,
            onSubmit: (link, name) => log('onSubmit $link "$name"'),
          ),
          CalendarFollowForm(
            error:
                "That link isn't a calendar. Check you copied the whole link.",
            onSubmit: (link, name) => log('onSubmit $link "$name"'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'FollowedCalendarRow',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 420,
      child: FollowedCalendarRow(
        calendar: FollowedCalendarItem(
          id: 1,
          name: 'School terms',
          colorIndex: 2,
          lastUpdated: galleryNow.subtract(const Duration(hours: 2)),
        ),
        now: galleryNow,
        onVisibleChanged: (visible) => log('onVisibleChanged $visible'),
        onRename: () => log('onRename'),
        onChangeColor: () => log('onChangeColor'),
        onStopFollowing: () => log('onStopFollowing'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'FollowedCalendarList',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 420,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 24,
        children: [
          FollowedCalendarList(
            calendars: [
              FollowedCalendarItem(
                id: 1,
                name: 'School terms',
                colorIndex: 2,
                lastUpdated: galleryNow.subtract(const Duration(hours: 2)),
              ),
              FollowedCalendarItem(
                id: 2,
                name: 'Under-11 fixtures',
                colorIndex: 1,
                visible: false,
                lastUpdated: galleryNow.subtract(const Duration(minutes: 20)),
              ),
              FollowedCalendarItem(
                id: 3,
                name: 'Swim club',
                colorIndex: 4,
                failing: true,
                lastUpdated: galleryNow.subtract(const Duration(days: 2)),
              ),
            ],
            now: galleryNow,
            onVisibleChanged: (id, visible) =>
                log('onVisibleChanged $id $visible'),
            onRename: (id) => log('onRename $id'),
            onChangeColor: (id) => log('onChangeColor $id'),
            onStopFollowing: (id) => log('onStopFollowing $id'),
          ),
          FollowedCalendarList(
            calendars: const [],
            now: galleryNow,
            onVisibleChanged: (id, visible) =>
                log('onVisibleChanged $id $visible'),
            onRename: (id) => log('onRename $id'),
            onChangeColor: (id) => log('onChangeColor $id'),
            onStopFollowing: (id) => log('onStopFollowing $id'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarDeletedEventsList',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 440,
      height: 360,
      child: CalendarDeletedEventsList(
        events: [
          CalendarDeletedEventItem(
            id: 101,
            title: 'Piano lesson',
            start: DateTime(2026, 9, 29, 16),
            end: DateTime(2026, 9, 29, 16, 45),
            repeat: CalendarRepeat.weekly,
            deletedAt: galleryNow.subtract(const Duration(hours: 2)),
            deletedBy: 'sam',
          ),
          CalendarDeletedEventItem(
            id: 102,
            title: 'School holiday',
            start: DateTime(2026, 10, 5),
            end: DateTime(2026, 10, 6),
            allDay: true,
            deletedAt: galleryNow.subtract(const Duration(days: 3)),
            deletedBy: 'ada',
          ),
        ],
        now: galleryNow,
        onRestore: (id) => log('CalendarDeletedEventsList.onRestore($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarColorDialog',
    group: 'Calendar',
    build: (context, log) => CalendarColorDialog(
      name: 'School terms',
      value: 2,
      onSelected: (index) => log('CalendarColorDialog.onSelected $index'),
      onCancel: () => log('CalendarColorDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'CalendarFollowedEventView',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 420,
      child: CalendarFollowedEventView(
        event: CalendarEventItem(
          eventId: 90,
          title: 'Half term',
          start: galleryToday,
          end: galleryToday.add(const Duration(days: 1)),
          allDay: true,
          colorIndex: 2,
          location: 'No school',
          readOnly: true,
        ),
        calendarName: 'School terms',
        notes: 'School closes at 1 PM on the Friday before.',
        onCopy: () => log('onCopy'),
        onClose: () => log('onClose'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarHolidayChip',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 240,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          CalendarHolidayChip(
            holiday: CalendarHolidayItem(
              date: galleryToday,
              title: 'Thanksgiving Day',
              source: 'United States',
            ),
            onTap: () => log('onTap Thanksgiving Day'),
          ),
          CalendarHolidayChip(
            holiday: CalendarHolidayItem(
              date: galleryToday,
              title: 'Boxing Day',
              source: 'Scotland, United Kingdom',
            ),
            dense: true,
            onTap: () => log('onTap Boxing Day'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarHolidayView',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 420,
      child: CalendarHolidayView(
        holiday: CalendarHolidayItem(
          date: galleryToday,
          title: 'Thanksgiving Day',
          source: 'United States',
        ),
        onAddEvent: () => log('onAddEvent'),
        onClose: () => log('onClose'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarHolidaysSettings',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 480,
      child: CalendarHolidaysSettings(
        canEdit: true,
        catalog: const [
          CalendarHolidayCountryOption(
            code: 'US',
            name: 'United States',
            hasObservances: true,
            subdivisions: [
              CalendarHolidaySubdivisionOption(code: 'CA', name: 'California'),
              CalendarHolidaySubdivisionOption(code: 'NY', name: 'New York'),
            ],
          ),
          CalendarHolidayCountryOption(
            code: 'GB',
            name: 'United Kingdom',
            subdivisions: [
              CalendarHolidaySubdivisionOption(code: 'ENG', name: 'England'),
              CalendarHolidaySubdivisionOption(code: 'SCT', name: 'Scotland'),
            ],
          ),
        ],
        selected: const [
          CalendarHolidayEntry(
            code: 'US',
            subdivision: 'CA',
            observances: true,
          ),
        ],
        calendars: const [
          CalendarHolidayCalendarOption(
            id: 'christian_western',
            name: 'Christian (Western)',
          ),
          CalendarHolidayCalendarOption(id: 'jewish', name: 'Jewish'),
          CalendarHolidayCalendarOption(
            id: 'islamic',
            name: 'Islamic',
            lunarNote:
                'Dates follow the standard lunar calendar and may shift by a '
                'day based on local moon sighting.',
          ),
        ],
        selectedCalendars: const ['jewish'],
        suggestedCountry: const CalendarHolidayCountryOption(
          code: 'US',
          name: 'United States',
          hasObservances: true,
        ),
        showHolidays: true,
        updateNoticeYear: 2034,
        onAddCountry: (code) => log('onAddCountry $code'),
        onSubdivisionChanged: (index, sub) =>
            log('onSubdivisionChanged $index $sub'),
        onObservancesChanged: (index, on) =>
            log('onObservancesChanged $index $on'),
        onRemoveCountry: (index) => log('onRemoveCountry $index'),
        onCalendarToggled: (id, on) => log('onCalendarToggled $id $on'),
        onShowHolidaysChanged: (on) => log('onShowHolidaysChanged $on'),
        onRetry: () => log('onRetry'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarSeriesScopeDialog',
    group: 'Calendar',
    build: (context, log) => CalendarSeriesScopeDialog(
      title: 'Soccer practice',
      action: CalendarSeriesAction.edit,
      initialFocus: CalendarSeriesScope.one,
      onThisEvent: () => log('CalendarSeriesScopeDialog.onThisEvent'),
      onThisAndFollowing: () =>
          log('CalendarSeriesScopeDialog.onThisAndFollowing'),
      onAllEvents: () => log('CalendarSeriesScopeDialog.onAllEvents'),
      onCancel: () => log('CalendarSeriesScopeDialog.onCancel'),
    ),
  ),
  GalleryEntry(
    name: 'CalendarPrintDialog',
    group: 'Calendar',
    // The choice lives here, as it lives in the app's page.
    build: (context, log) {
      var layout = CalendarPrintLayout.month;
      var large = false;
      var includeHolidays = true;
      return StatefulBuilder(
        builder: (context, setState) => CalendarPrintDialog(
          subject: "Sam's calendar, February 2026",
          layout: layout,
          largePrint: large,
          canIncludeHolidays: true,
          includeHolidays: includeHolidays,
          onLayoutChanged: (value) {
            log('CalendarPrintDialog.onLayoutChanged(${value.name})');
            setState(() => layout = value);
          },
          onLargePrintChanged: (value) {
            log('CalendarPrintDialog.onLargePrintChanged($value)');
            setState(() => large = value);
          },
          onIncludeHolidaysChanged: (value) {
            log('CalendarPrintDialog.onIncludeHolidaysChanged($value)');
            setState(() => includeHolidays = value);
          },
          onPrint: () => log('CalendarPrintDialog.onPrint'),
          onCancel: () => log('CalendarPrintDialog.onCancel'),
        ),
      );
    },
  ),
  GalleryEntry(
    name: 'CalendarMonthGrid',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        for (final width in const [900.0, 390.0])
          FramedViewport(
            width: width,
            height: 620,
            child: CalendarMonthGrid(
              month: galleryToday,
              today: galleryToday,
              selectedDay: galleryToday,
              events: galleryEvents,
              onDayTap: (day) => log('onDayTap ${CalendarDates.key(day)}'),
              onDayLongPress: (day) =>
                  log('onDayLongPress ${CalendarDates.key(day)}'),
              onAddTap: (day) => log('onAddTap ${CalendarDates.key(day)}'),
              onEventTap: (item) => log('onEventTap ${item.key}'),
              onAddEvent: () => log('onAddEvent'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarMonthView',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        for (final (width, day) in [
          (390.0, galleryToday),
          (390.0, CalendarDates.addDays(galleryToday, 1)),
          (900.0, galleryToday),
        ])
          FramedViewport(
            width: width,
            height: 620,
            child: CalendarMonthView(
              selectedDay: day,
              today: galleryToday,
              events: galleryEvents,
              onDaySelected: (day) =>
                  log('onDaySelected ${CalendarDates.key(day)}'),
              onDayOpen: (day) => log('onDayOpen ${CalendarDates.key(day)}'),
              onDayLongPress: (day) =>
                  log('onDayLongPress ${CalendarDates.key(day)}'),
              onAddTap: (day) => log('onAddTap ${CalendarDates.key(day)}'),
              onEventTap: (item) => log('onEventTap ${item.key}'),
              onAddEvent: () => log('onAddEvent'),
              onAddOn: (day) => log('onAddOn ${CalendarDates.key(day)}'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarPeriodHeader',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 420,
      child: CalendarPeriodHeader(
        title: 'Sep 27 – Oct 3, 2026',
        previousTooltip: 'Previous week',
        nextTooltip: 'Next week',
        onPrevious: () => log('onPrevious'),
        onNext: () => log('onNext'),
        onTitleTap: () => log('onTitleTap'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarEventPeople',
    group: 'Calendar',
    build: (context, log) => const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        CalendarEventPeople(people: ['maya']),
        CalendarEventPeople(people: ['maya', 'sam']),
        CalendarEventPeople(people: ['maya', 'sam', 'robin', 'jo', 'lee']),
        CalendarEventPeople(people: ['maya', 'sam'], size: 28),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarPersonColors',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 480,
      child: Column(
        spacing: 16,
        children: [
          CalendarPersonColors(
            people: const [
              CalendarPersonColorItem(
                username: 'maya',
                colorIndex: 0,
                isYou: true,
              ),
              CalendarPersonColorItem(username: 'sam', colorIndex: 1),
              CalendarPersonColorItem(username: 'robin', colorIndex: 4),
            ],
            onChanged: (name, index) => log('onChanged $name $index'),
          ),
          CalendarPersonColors(
            people: const [],
            isLoading: true,
            onChanged: (name, index) => log('onChanged $name $index'),
          ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarPersonFilter',
    group: 'Calendar',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        for (final (mine, person, people) in const [
          (false, null, <String>[]),
          (true, null, <String>['maya', 'sam', 'robin']),
          (false, 'sam', <String>['maya', 'sam', 'robin']),
        ])
          CalendarPersonFilter(
            mine: mine,
            person: person,
            people: people,
            colors: const {'maya': 0, 'sam': 1, 'robin': 4},
            myColor: 0,
            onEveryone: () => log('onEveryone'),
            onMine: () => log('onMine'),
            onPerson: (name) => log('onPerson $name'),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarReminderBanner',
    group: 'Calendar',
    build: (context, log) => SizedBox(
      width: 640,
      child: Column(
        spacing: 12,
        children: [
          for (final item in galleryEvents.where(
            (e) => e.eventId == 14 || (e.eventId == 5),
          ))
            CalendarReminderBanner(
              item: item,
              now: galleryNow,
              onOpen: () => log('onOpen ${item.key}'),
              onDismiss: () => log('onDismiss ${item.key}'),
            ),
        ],
      ),
    ),
  ),
  GalleryEntry(
    name: 'CalendarTimeGrid',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        for (final (width, week) in const [
          (900.0, true),
          (390.0, true),
          (390.0, false),
        ])
          FramedViewport(
            width: width,
            height: 620,
            child: CalendarTimeGrid(
              days: week ? CalendarDates.weekOf(galleryToday) : [galleryToday],
              today: galleryToday,
              now: galleryNow,
              initialHour: 8,
              events: galleryEvents,
              onSlotTap: (start) => log('onSlotTap $start'),
              onEventTap: (item) => log('onEventTap ${item.key}'),
              onEventReschedule: (item, start, end) =>
                  log('onEventReschedule ${item.key} $start $end'),
              onDayTap: (day) => log('onDayTap ${CalendarDates.key(day)}'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarSearchResults',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        for (final (width, empty, loading) in const [
          (900.0, false, false),
          (390.0, false, false),
          (390.0, true, false),
          (390.0, false, true),
        ])
          FramedViewport(
            width: width,
            height: 520,
            child: CalendarSearchResults(
              comingUp: empty || loading
                  ? const []
                  : galleryEvents
                        .where((e) => e.allDay || e.end.isAfter(galleryNow))
                        .take(2)
                        .toList(),
              earlier: empty || loading
                  ? const []
                  : [
                      CalendarEventItem(
                        eventId: 91,
                        title: 'Boiler service',
                        start: CalendarDates.addDays(
                          galleryToday,
                          -18,
                        ).add(const Duration(hours: 10)),
                        end: CalendarDates.addDays(
                          galleryToday,
                          -18,
                        ).add(const Duration(hours: 11, minutes: 30)),
                        location: 'Basement',
                        colorIndex: 1,
                      ),
                    ],
              hasSearched: !loading,
              isLoading: loading,
              onEventTap: (item) => log('onEventTap ${item.key}'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarUpcomingList',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        for (final (width, empty) in const [
          (900.0, false),
          (390.0, false),
          (390.0, true),
        ])
          FramedViewport(
            width: width,
            height: 620,
            child: CalendarUpcomingList(
              days: [
                for (var i = 0; i < 7; i++)
                  CalendarDayEvents(
                    day: CalendarDates.addDays(galleryToday, i),
                    events: empty
                        ? const []
                        : galleryEvents
                              .where(
                                (e) =>
                                    CalendarDates.isSameDay(
                                      e.start,
                                      CalendarDates.addDays(galleryToday, i),
                                    ) &&
                                    (e.allDay || e.end.isAfter(galleryNow)),
                              )
                              .toList(),
                  ),
              ],
              today: galleryToday,
              now: galleryNow,
              hasMore: !empty,
              onShowMore: () => log('onShowMore'),
              onEventTap: (item) => log('onEventTap ${item.key}'),
              onAddEvent: () => log('onAddEvent'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'CalendarAgendaList',
    group: 'Calendar',
    build: (context, log) => Wrap(
      spacing: 24,
      runSpacing: 24,
      children: [
        for (final (width, loading, empty) in const [
          (390.0, false, false),
          (390.0, true, false),
          (390.0, false, true),
          (900.0, false, false),
        ])
          FramedViewport(
            width: width,
            height: 620,
            child: CalendarAgendaList(
              days: [
                for (final day in CalendarDates.weekOf(galleryToday))
                  CalendarDayEvents(
                    day: day,
                    events: loading || empty
                        ? const []
                        : galleryEvents
                              .where(
                                (e) => e.dates.any(
                                  (d) => CalendarDates.isSameDay(d, day),
                                ),
                              )
                              .toList(),
                  ),
              ],
              today: galleryToday,
              isLoading: loading,
              nextEvent: empty ? galleryEvents.last : null,
              onNextEventTap: (item) => log('onNextEventTap ${item.key}'),
              onEventTap: (item) => log('onEventTap ${item.key}'),
            ),
          ),
      ],
    ),
  ),
  GalleryEntry(
    name: 'ApiEndpointList',
    group: 'API explorer',
    build: (context, log) => SizedBox(
      height: 640,
      child: ApiEndpointList(
        endpoints: _galleryApiEndpoints,
        expandedId: _galleryApiEndpoints.first.id,
        expandedChild: ApiEndpointDetails(
          endpoint: _galleryApiEndpoints.first,
          onSend: (input) =>
              log('ApiEndpointDetails.onSend(${input.parameters})'),
        ),
        onSearchChanged: (text) =>
            log('ApiEndpointList.onSearchChanged($text)'),
        onToggle: (id) => log('ApiEndpointList.onToggle($id)'),
      ),
    ),
  ),
  GalleryEntry(
    name: 'ApiEndpointDetails',
    group: 'API explorer',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 32,
      children: [
        ApiEndpointDetails(
          endpoint: _galleryApiEndpoints[1],
          input: const ApiTryItInput(parameters: {'path': 'Photos'}),
          onInputChanged: (input) =>
              log('ApiEndpointDetails.onInputChanged(${input.parameters})'),
          onSend: (input) =>
              log('ApiEndpointDetails.onSend(${input.parameters})'),
          response: const ApiResponseItem(
            statusCode: 200,
            headers: {'content-type': 'application/json'},
            body: '{\n  "path": "Photos",\n  "entries": []\n}',
            truncated: true,
          ),
        ),
        ApiEndpointDetails(
          endpoint: _galleryApiEndpoints[2],
          onSend: (input) => log('ApiEndpointDetails.onSend(${input.body})'),
          isSending: true,
        ),
        ApiEndpointDetails(
          endpoint: _galleryApiEndpoints[3],
          onSend: (input) => log('ApiEndpointDetails.onSend'),
          error: "Couldn't reach the Quark.",
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'SlideshowView',
    group: 'Slideshow',
    build: (context, log) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 320,
          child: SlideshowView(
            image: MemoryImage(_gallerySlide),
            slideId: 'beach',
            isPlaying: true,
            intervalSeconds: 5,
            shuffle: false,
            position: 2,
            count: 24,
            controlsVisible: true,
            musicTitle: 'Blue',
            onActivity: () => log('SlideshowView.onActivity'),
            onPlayPause: () => log('SlideshowView.onPlayPause'),
            onPrevious: () => log('SlideshowView.onPrevious'),
            onNext: () => log('SlideshowView.onNext'),
            onIntervalChanged: (s) => log('SlideshowView.onIntervalChanged $s'),
            onShuffleChanged: (on) => log('SlideshowView.onShuffleChanged $on'),
            onMusic: () => log('SlideshowView.onMusic'),
            onCast: () => log('SlideshowView.onCast'),
            onExit: () => log('SlideshowView.onExit'),
          ),
        ),
        const SizedBox(height: 16),
        // The reduced-motion variant, paused and shuffled, with no music on
        // the Quark: photos change at once, with no cross-fade.
        SizedBox(
          height: 320,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: SlideshowView(
              image: MemoryImage(_gallerySlide),
              slideId: 'beach',
              isPlaying: false,
              intervalSeconds: 10,
              shuffle: true,
              position: 0,
              count: 3,
              controlsVisible: true,
              onActivity: () => log('SlideshowView.onActivity'),
              onPlayPause: () => log('SlideshowView.onPlayPause'),
              onPrevious: () => log('SlideshowView.onPrevious'),
              onNext: () => log('SlideshowView.onNext'),
              onIntervalChanged: (s) =>
                  log('SlideshowView.onIntervalChanged $s'),
              onShuffleChanged: (on) =>
                  log('SlideshowView.onShuffleChanged $on'),
              onExit: () => log('SlideshowView.onExit'),
            ),
          ),
        ),
      ],
    ),
  ),

  GalleryEntry(
    name: 'CastTargetPicker',
    group: 'Slideshow',
    build: (context, log) => CastTargetPicker(
      targets: const [
        CastTarget(id: 'living', name: 'Living room TV'),
        CastTarget(id: 'bedroom', name: 'Bedroom TV'),
      ],
      castingTo: 'Bedroom TV',
      startingId: 'living',
      error: 'The TV did not answer.',
      onSelected: (id) => log('CastTargetPicker.onSelected $id'),
      onOpenRemote: () => log('CastTargetPicker.onOpenRemote'),
    ),
  ),

  GalleryEntry(
    name: 'CastRemote',
    group: 'Slideshow',
    build: (context, log) => SizedBox(
      height: 360,
      child: CastRemote(
        targetName: 'Living room TV',
        image: MemoryImage(_gallerySlide),
        isPlaying: true,
        position: 2,
        count: 24,
        onPlayPause: () => log('CastRemote.onPlayPause'),
        onPrevious: () => log('CastRemote.onPrevious'),
        onNext: () => log('CastRemote.onNext'),
        onStop: () => log('CastRemote.onStop'),
      ),
    ),
  ),

  GalleryEntry(
    name: 'SlideshowMusicPicker',
    group: 'Slideshow',
    build: (context, log) => SlideshowMusicPicker(
      options: const [
        SlideshowMusicOption(
          id: 'blue',
          title: 'Blue',
          subtitle: 'Joni Mitchell',
        ),
        SlideshowMusicOption(
          id: 'kind-of-blue',
          title: 'Kind of Blue',
          subtitle: 'Miles Davis',
        ),
      ],
      selectedId: 'blue',
      onSelected: (id) => log('SlideshowMusicPicker.onSelected $id'),
    ),
  ),
  GalleryEntry(
    name: 'QuarkGoogleDriveImportView',
    group: 'Google Drive Import',
    build: (context, log) => QuarkGoogleDriveImportView(
      isLoading: false,
      isSubmitting: false,
      relayConfigured: false,
      drives: const [
        GoogleDriveDestinationDrive(
          serial: '',
          name: 'Internal drive',
          isInternal: true,
          freeBytes: 128 * 1024 * 1024 * 1024,
        ),
        GoogleDriveDestinationDrive(
          serial: 'USB-90C82C65',
          name: 'Backup USB',
          isInternal: false,
          freeBytes: 2 * 1024 * 1024 * 1024 * 1024,
        ),
      ],
      selectedDriveSerial: '',
      jobs: const [
        GoogleDriveImportJob(
          id: 12,
          name: 'Import Google Drive 2026-12-17',
          status: 'completed',
          progress: 1.0,
          phase: GoogleDriveImportPhase.completed,
          destinationSerial: '',
          destinationPath: 'Google Drive 2026-12-17',
          reportPath: 'Google Drive 2026-12-17/Import report.txt',
          totalFiles: 140,
          completedFiles: 138,
          exportedFiles: 22,
          skippedFiles: 3,
          failedFiles: 2,
          blobBytesTotal: 1500000000,
          bytesWritten: 1620000000,
          freeSpaceBytes: 126000000000,
          message: 'Imported 138 files (22 exported)',
        ),
      ],
      onSelectDrive: (serial) =>
          log('QuarkGoogleDriveImportView.onSelectDrive $serial'),
      onStartRelayAuth: () =>
          log('QuarkGoogleDriveImportView.onStartRelayAuth'),
      onStartDesktopAuth: (clientId, _) =>
          log('QuarkGoogleDriveImportView.onStartDesktopAuth $clientId'),
      onOpenAuthUrl: (url) =>
          log('QuarkGoogleDriveImportView.onOpenAuthUrl $url'),
      onCompleteRelayImport: () =>
          log('QuarkGoogleDriveImportView.onCompleteRelayImport'),
      onCompleteDesktopImport: (code) =>
          log('QuarkGoogleDriveImportView.onCompleteDesktopImport $code'),
      onResetAuth: () => log('QuarkGoogleDriveImportView.onResetAuth'),
      onResumeJob: (id) => log('QuarkGoogleDriveImportView.onResumeJob $id'),
      onCancelJob: (id) => log('QuarkGoogleDriveImportView.onCancelJob $id'),
      onOpenDestinationFolder: (serial, path) => log(
        'QuarkGoogleDriveImportView.onOpenDestinationFolder $serial/$path',
      ),
      onOpenReportFile: (serial, path) =>
          log('QuarkGoogleDriveImportView.onOpenReportFile $serial/$path'),
    ),
  ),
];

/// Fake endpoints for the API explorer entries: one per marker.
const List<ApiEndpointItem> _galleryApiEndpoints = [
  ApiEndpointItem(
    id: 'get_api_v1_health',
    method: 'GET',
    path: '/api/v1/health',
    tag: 'health',
    summary: 'Report whether the server is up',
    description: 'Answers 200 with the server version while it is running.',
    responses: [
      ApiResponseSchemaItem(
        status: '200',
        description: 'OK',
        schema: '{\n  "status": "string",\n  "version": "string"\n}',
      ),
    ],
    callers: ['HealthService.getHealth'],
  ),
  ApiEndpointItem(
    id: 'get_api_v1_files_path',
    method: 'GET',
    path: '/api/v1/files/{path}',
    tag: 'files',
    summary: 'List a folder',
    parameters: [
      ApiParameterItem(
        name: 'path',
        location: ApiParameterLocation.path,
        required: true,
        type: 'string',
        description: 'The folder, relative to the files root.',
      ),
      ApiParameterItem(
        name: 'serial',
        location: ApiParameterLocation.query,
        type: 'string',
        description: 'The drive to list. Empty lists the internal drive.',
      ),
    ],
    responses: [ApiResponseSchemaItem(status: '200', description: 'OK')],
    callers: ['FilesService.list'],
  ),
  ApiEndpointItem(
    id: 'post_api_v1_users',
    method: 'POST',
    path: '/api/v1/users',
    tag: 'users',
    summary: 'Create a user',
    requestSchema: '{\n  "username": "string",\n  "password": "string"\n}',
    bodySkeleton: '{\n  "username": "",\n  "password": ""\n}',
  ),
  ApiEndpointItem(
    id: 'delete_api_v1_files_trash',
    method: 'DELETE',
    path: '/api/v1/files/trash',
    tag: 'files',
    summary: 'Empty the trash',
    callers: ['TrashService.empty'],
    inSwagger: false,
  ),
];

/// The fake photo tags and filters the photo tag entries share.
const List<PhotoTagItem> _galleryPhotoTags = [
  PhotoTagItem(id: '1', name: 'beach', count: 24),
  PhotoTagItem(id: '2', name: 'birthday', count: 1),
  PhotoTagItem(id: '3', name: 'grandma', count: 57),
  PhotoTagItem(id: '4', name: 'garden', count: 9),
];

const List<PhotoTagItem> _galleryPhotoTagsOnPhoto = [
  PhotoTagItem(id: '1', name: 'beach'),
  PhotoTagItem(id: '3', name: 'grandma'),
  PhotoTagItem(id: '12', name: 'sunset', ownerName: 'sam'),
];

const List<PhotoFilterItem> _galleryPhotoFilters = [
  PhotoFilterItem(id: 'favorites', label: 'Favorites', icon: QuarkIcons.star),
  PhotoFilterItem(id: 'tag:1', label: 'beach', icon: QuarkIcons.photo_tag),
  PhotoFilterItem(id: 'tag:3', label: 'grandma', icon: QuarkIcons.photo_tag),
];

/// The fake photo categories the photo entries share.
const List<PhotoCategoryEntry> _galleryCategories = [
  PhotoCategoryEntry(
    id: 'all',
    label: 'All',
    count: 142,
    icon: QuarkIcons.photo_library,
  ),
  PhotoCategoryEntry(
    id: 'quark',
    label: 'Quark',
    count: 128,
    icon: QuarkIcons.cloud,
  ),
  PhotoCategoryEntry(
    id: 'mobile',
    label: 'Mobile',
    count: 14,
    icon: QuarkIcons.smartphone,
  ),
  PhotoCategoryEntry(
    id: 'favorites',
    label: 'Favorites',
    count: 9,
    icon: QuarkIcons.star,
  ),
];

/// The fake album tree the album entries share: system albums and To-Do,
/// then a collection and a user album with sub-albums.
const List<AlbumItem> _galleryAlbumList = [
  AlbumItem(
    id: 1,
    name: 'Favorites',
    itemCount: 9,
    isSystem: true,
    isFavorites: true,
  ),
  AlbumItem(id: 2, name: 'Recently added', itemCount: 30, isSystem: true),
  AlbumItem(
    id: 7,
    name: 'To-Do',
    itemCount: 14,
    isCollection: true,
    isInbox: true,
  ),
  AlbumItem(id: 6, name: 'Screenshots', itemCount: 57, isCollection: true),
  AlbumItem(
    id: 3,
    name: 'Trips',
    itemCount: 128,
    coverId: 'trips.jpg',
    children: [
      AlbumItem(
        id: 4,
        name: 'Iceland',
        parentId: 3,
        itemCount: 40,
        coverId: 'iceland.jpg',
      ),
      AlbumItem(id: 5, name: 'Japan', parentId: 3, itemCount: 88),
    ],
  ),
];

/// A fake album cover (#4194): a color picked by the album, standing in for
/// the photo the app draws.
Widget _galleryAlbumCover(BuildContext context, AlbumItem album) => ColoredBox(
  color: Colors.primaries[album.id % Colors.primaries.length].shade300,
);

/// The fake upload targets: the built-in disk, a plugged-in drive that is the
/// default storage device, and one that is plugged in but cannot be chosen.
const List<UploadTarget> _galleryTargets = [
  UploadTarget(serial: '', name: '', mountPoint: '/data', isInternal: true),
  UploadTarget(
    serial: 'usb-1',
    name: 'Backup drive',
    mountPoint: '/mnt/usb',
    isDefault: true,
  ),
  UploadTarget(
    serial: 'usb-2',
    name: 'Old drive',
    unavailableReason: 'Not enabled. Mount it under Settings > Storage.',
  ),
];

/// The fake SSH keys: one with a comment, one without.
const List<SshKeyItem> _gallerySshKeys = [
  SshKeyItem(
    fingerprint: 'SHA256:4mKq0mB3fY3x9vX1nC8o2wz3d5b7h1QeRk9ZcTt0aLs',
    type: 'ssh-ed25519',
    comment: 'me@laptop',
  ),
  SshKeyItem(
    fingerprint: 'SHA256:Zp1yF0vH8wQ2c5nKj7rT3xB9mLd4sAe6gUo1iVb2hNk',
    type: 'ssh-rsa',
  ),
];

/// The fake jobs: one of every state the list draws.
const List<UploadItem> _galleryUploads = [
  UploadItem(
    id: 'upload-1',
    fileName: 'takeout-20261103-001.zip',
    destination: 'To Imports on an external drive',
    status: UploadItemStatus.uploading,
    sentBytes: 900 * 1024 * 1024,
    totalBytes: 2 * 1024 * 1024 * 1024,
    bytesPerSecond: 11 * 1024 * 1024,
    remaining: Duration(minutes: 2),
    canCancel: true,
  ),
  UploadItem(
    id: 'upload-2',
    fileName: 'takeout-20261103-002.zip',
    destination: 'To Imports on an external drive',
    status: UploadItemStatus.finishing,
    sentBytes: 2 * 1024 * 1024 * 1024,
    totalBytes: 2 * 1024 * 1024 * 1024,
  ),
  UploadItem(
    id: 'upload-3',
    fileName: 'vacation.mov',
    destination: 'To Videos',
    status: UploadItemStatus.completed,
    sentBytes: 350 * 1024 * 1024,
    totalBytes: 350 * 1024 * 1024,
  ),
];

const List<JobItem> _galleryJobs = [
  JobItem(
    id: 4,
    name: 'Convert vacation.mkv to MOV',
    status: JobItemStatus.running,
    progress: 0.45,
    attempts: 1,
    elapsed: Duration(seconds: 83),
    canCancel: true,
  ),
  JobItem(
    id: 3,
    name: 'Convert clip.avi to MP4',
    status: JobItemStatus.running,
    progress: 0.9,
    attempts: 1,
    elapsed: Duration(seconds: 4),
    isQuickCopy: true,
    canCancel: true,
  ),
  JobItem(
    id: 2,
    name: 'Convert party.mov to MP4',
    status: JobItemStatus.pending,
    canCancel: true,
  ),
  JobItem(
    id: 1,
    name: 'Convert old.wmv to MP4',
    status: JobItemStatus.failed,
    attempts: 2,
    elapsed: Duration(minutes: 12, seconds: 5),
    canRetry: true,
  ),
  JobItem(
    id: 0,
    name: 'Convert birthday.mkv to MP4',
    status: JobItemStatus.completed,
    progress: 1,
    attempts: 1,
    elapsed: Duration(hours: 1, minutes: 2, seconds: 3),
  ),
];

/// Parsed once, the way a page's controller would, not in a build.
final QuarkMarkdownDocument _galleryMarkdownDiagram =
    QuarkMarkdownDocument.parse('''
The route, drawn:

```mermaid
flowchart LR
  Home --> Lake --> Ridge
```
''');

final QuarkMarkdownDocument _galleryMarkdown = QuarkMarkdownDocument.parse('''
# Trip notes

Packing for **two weeks** in the *north*, ~~by train~~ by car. See the
[route](https://example.com/route) and run `make pack` first.

## To do

- [x] Book the cabin
- [ ] Rent a car
- Bring:
  1. Boots
  2. A map

> Leave early. The pass closes at dusk.

```dart
void main() {
  final days = 14; // two weeks
  print('Leaving in \$days days');
}
```

| Day | Stop        | Distance |
| :-- | :---------: | -------: |
| 1   | Lake cabin  |   320 km |
| 2   | Ridge camp  |    85 km |

---

![The cabin at dawn](photos/cabin.jpg)

<script>alert("raw HTML is shown, never run")</script>
''');

final QuarkMarkdownDocument _galleryMarkdownImage = QuarkMarkdownDocument.parse(
  'The cabin: ![The cabin at dawn](photos/cabin.jpg), and a '
  '[link](https://example.com) nobody handles.',
);

final QuarkDocument _galleryDocument = QuarkDocument.parse('''
{"type":"meta","version":1,"format":"docx","title":"Q3 report"}
{"type":"heading","level":1,"runs":[{"text":"Quarterly report"}]}
{"type":"paragraph","align":"justify","runs":[{"text":"Revenue "},{"text":"rose","bold":true},{"text":" again. Read the ","italic":true},{"text":"forecast","link":"reports/forecast.docx"},{"text":" next."}]}
{"type":"listItem","ordered":true,"level":0,"marker":"1.","runs":[{"text":"Review the regional totals"}]}
{"type":"listItem","ordered":true,"level":1,"marker":"a.","runs":[{"text":"North America"}]}
{"type":"table","rows":[{"cells":[{"colSpan":2,"rowSpan":1,"blocks":[{"type":"paragraph","runs":[{"text":"Revenue by quarter","bold":true}]}]}]},{"cells":[{"colSpan":1,"rowSpan":1,"blocks":[{"type":"paragraph","runs":[{"text":"Q2"}]}]},{"colSpan":1,"rowSpan":1,"blocks":[{"type":"paragraph","runs":[{"text":"Q3"}]}]}]}]}
{"type":"image","part":"word/media/chart.png","alt":"Revenue chart","width":640,"height":360}
{"type":"image","external":true,"alt":"Partner logo"}
{"type":"omitted","what":"embedded spreadsheet"}
{"type":"pageBreak"}
{"type":"paragraph","runs":[{"text":"Appendix"}]}
{"type":"end","truncated":true,"words":1234,"characters":7020,"paragraphs":88,"pages":12,"warnings":["1 embedded object not shown"]}
''');

final DocumentProperties _galleryDocumentProperties = DocumentProperties(
  title: 'Q3 report',
  author: 'Ada Lovelace',
  subject: 'Revenue and forecasts',
  created: DateTime(2026, 7, 1, 9, 30),
  modified: DateTime(2026, 10, 15, 14, 5),
  pages: 12,
  words: 1234,
  characters: 7020,
  application: 'LibreOffice Writer',
  countsSource: 'saved',
);

const List<String> _galleryCodeLines = [
  "import 'package:flutter/material.dart';",
  '',
  '/// Counts taps, and remembers the highest count it has reached.',
  'class Counter extends ChangeNotifier {',
  '  int _count = 0;',
  '  int _highest = 0;',
  '',
  '  /// The current count.',
  '  int get count => _count;',
  '',
  '  /* The highest count so far,',
  '     kept across resets. */',
  '  int get highest => _highest;',
  '',
  '  void increment() {',
  '    _count += 1;',
  '    if (_count > _highest) _highest = _count;',
  '    notifyListeners();',
  '  }',
  '',
  '  void reset() {',
  '    _count = 0;',
  '    notifyListeners();',
  '  }',
  '',
  "  String describe() => 'Tapped \$_count times, and the most it has ever been is \$_highest, which is a long line so that wrapping has something to do.';",
  '}',
  '',
  'void main() {',
  '  final counter = Counter()..increment();',
  '  print(counter.describe());',
  '}',
];

const List<String> _galleryJsonLines = [
  '{',
  '  "name": "quark",',
  '  "port": 8080,',
  '  "secure": true,',
  '  "hosts": ["quark.local", "192.168.1.20"],',
  '  "description": "A self-hosted personal cloud, served from a device in your home, with a description long enough to wrap.",',
  '  "backup": null',
  '}',
];

/// Fake copy for the help button and dialog entries.
const List<QuarkHelpTopic> _galleryHelpTopics = [
  QuarkHelpTopic(
    heading: 'Unified',
    body:
        'Every drive in one list. A folder that exists on several drives '
        'shows once, with its contents merged.',
    icon: QuarkIcons.view_list_rounded,
  ),
  QuarkHelpTopic(
    heading: 'Per-device',
    body: 'Each drive in its own section, so you can see what lives where.',
    icon: QuarkIcons.grid_view,
  ),
  QuarkHelpTopic(
    heading: 'Device tags',
    body:
        'The colored tag on a file names the drive it is on. Hover or long '
        'press a tag to see the full name.',
  ),
];

/// A 4x3 photo of colored squares for the slideshow entries.
final Uint8List _gallerySlide = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x03,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x3B, 0x96, 0x39, 0x91, 0x00, 0x00, 0x00,
  0x1F, 0x49, 0x44, 0x41, 0x54, 0x78, 0xDA, 0x63, 0x70, 0xCB, 0x5B, 0x50,
  0xB1, 0xE0, 0xC4, 0x89, 0x55, 0x15, 0x51, 0x3D, 0x51, 0x0C, 0x70, 0x16,
  0x50, 0x94, 0x01, 0xCE, 0x02, 0x8A, 0x02, 0x00, 0x77, 0x72, 0x13, 0x1B,
  0x55, 0x4D, 0x65, 0x42, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
  0xAE, 0x42, 0x60, 0x82,
]);

/// Two presets for the editor's preset gallery entries.
final _galleryPresets = [
  PhotoPreset(
    id: 'warm',
    name: 'Warm',
    adjustments: const PhotoAdjustments().withValue(PhotoAdjustment.tint, 0.2),
  ),
  PhotoPreset(
    id: 'lift',
    name: 'Lift the shadows',
    adjustments: const PhotoAdjustments().withValue(
      PhotoAdjustment.shadows,
      0.4,
    ),
  ),
];

/// The books the Books gallery entries show: one started, one finished, a
/// PDF, one on a USB drive, and a title too long for one line.
const _galleryCollections = [
  BookCollectionItem(id: '1', name: 'Book club', bookCount: 4),
  BookCollectionItem(id: '2', name: 'To read on holiday', bookCount: 1),
  BookCollectionItem(id: '3', name: 'For the grandchildren', bookCount: 12),
  BookCollectionItem(id: '4', name: 'Empty for now'),
];

/// The authors the Books gallery entries show, the last standing for the
/// books that name none.
const _galleryAuthors = [
  BookGroupItem(id: 'jane austen', name: 'Jane Austen', bookCount: 6),
  BookGroupItem(id: 'margaret ellis', name: 'Margaret Ellis', bookCount: 1),
  BookGroupItem(id: '', name: 'Unknown author', bookCount: 3),
];

/// The series the Books gallery entries show.
const _gallerySeries = [
  BookGroupItem(id: 'little house', name: 'Little House', bookCount: 41),
  BookGroupItem(
    id: 'the lord of the rings',
    name: 'The Lord of the Rings',
    bookCount: 3,
  ),
];

const _galleryBooks = [
  BookItem(
    id: 'austen/pride.epub',
    title: 'Pride and Prejudice',
    author: 'Jane Austen',
    progress: 0.4,
  ),
  BookItem(
    id: 'cooking/farmhouse.epub',
    title: 'The Old Farmhouse Cookbook',
    author: 'Margaret Ellis',
    finished: true,
  ),
  BookItem(id: 'papers/tax-guide.pdf', title: 'Tax guide 2026', isPdf: true),
  BookItem(
    id: 'STICK_garden.epub',
    title: 'A Year in the Garden',
    author: 'Ruth Hale',
    drive: 'Holiday stick',
  ),
  BookItem(
    id: 'long.epub',
    title:
        'The Remarkable and Somewhat Lengthy Adventures of a Very Patient '
        'Reader',
    author: 'An Author With A Long Name, And A Second Author',
    progress: 0.05,
  ),
];

/// The nested table of contents the `QuarkBookContents` entry shows.
const _galleryContents = [
  BookContentsEntry(title: 'Cover', chapter: 0),
  BookContentsEntry(
    title: 'Part One: The Old Buccaneer',
    chapter: 1,
    children: [
      BookContentsEntry(title: 'The Old Sea-dog', chapter: 1),
      BookContentsEntry(title: 'Black Dog', chapter: 3),
      BookContentsEntry(title: 'The Black Spot', chapter: 5),
    ],
  ),
  BookContentsEntry(
    title: 'Part Two: The Sea-cook',
    chapter: 7,
    children: [
      BookContentsEntry(title: 'I Go to Bristol', chapter: 7),
      BookContentsEntry(title: 'At the Sign of the Spy-glass', chapter: 8),
    ],
  ),
];

/// Sample matches the `QuarkBookSearchResults` entry displays.
const _gallerySearchHits = [
  BookSearchHit(
    locator: BookLocator(chapter: 1, block: 2, offset: 24),
    length: 8,
    chapter: 'The Old Sea-dog',
    snippet: 'He spoke of maps and buried treasure hidden on a distant isle.',
    matchStart: 28,
    matchEnd: 36,
  ),
  BookSearchHit(
    locator: BookLocator(chapter: 1, block: 6, offset: 10),
    length: 8,
    chapter: 'The Old Sea-dog',
    snippet: 'Nobody knew where the treasure had been stowed away.',
    matchStart: 22,
    matchEnd: 30,
  ),
  BookSearchHit(
    locator: BookLocator(chapter: 3, block: 1, offset: 4),
    length: 8,
    chapter: 'Black Dog',
    snippet: 'The treasure chart lay folded inside the oilskin packet.',
    matchStart: 4,
    matchEnd: 12,
  ),
];

/// Sample marks the `QuarkBookNotebook` entry shows.
const _galleryNotebookEntries = [
  BookNotebookEntry(
    id: 'bm-1',
    kind: BookNotebookEntryKind.bookmark,
    chapterTitle: 'The Old Sea-dog',
    excerpt: 'The Squire, the Doctor, and the rest of these gentlemen…',
    note: 'Re-read the opening paragraph.',
    locationLabel: '4%',
  ),
  BookNotebookEntry(
    id: 'hl-1',
    kind: BookNotebookEntryKind.highlight,
    chapterTitle: 'The Old Sea-dog',
    excerpt:
        'Fifteen men on the dead man’s chest — Yo-ho-ho, and a bottle of rum!',
    color: BookHighlightColor.yellow,
    locationLabel: '12%',
  ),
  BookNotebookEntry(
    id: 'hl-2',
    kind: BookNotebookEntryKind.highlight,
    chapterTitle: 'Black Dog',
    excerpt:
        'He was a pale, tallowy creature, wanting two fingers of the left hand.',
    note: 'First appearance of Black Dog.',
    color: BookHighlightColor.green,
    locationLabel: '24%',
  ),
  BookNotebookEntry(
    id: 'hl-3',
    kind: BookNotebookEntryKind.highlight,
    chapterTitle: 'The Black Spot',
    excerpt: 'Passage from an older edition no longer present in this file.',
    color: BookHighlightColor.blue,
    unanchoredLabel: 'not found in this edition',
  ),
];

const _measureNetworks = [
  RemoteAccessMeasureNetwork(id: 'home_wifi', label: 'Home Wi-Fi'),
  RemoteAccessMeasureNetwork(id: 'other_wifi', label: 'Other Wi-Fi'),
  RemoteAccessMeasureNetwork(id: 'mobile_data', label: 'Mobile data'),
  RemoteAccessMeasureNetwork(id: 'hotspot', label: 'Phone hotspot'),
];
