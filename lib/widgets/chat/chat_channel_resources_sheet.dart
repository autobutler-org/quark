import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_resources_controller.dart';
import 'package:quark/models/chat_channel_resource.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/services/album_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The open channel's standing resources (#5538) as a
/// `QuarkChannelResourceList`, fed from [resources] and kept current as it
/// changes.
///
/// Tapping an unlocked row fires [onSelect] to check live access and navigate
/// to the underlying doc, sheet, folder, file, or photo album; when
/// [canManage] is true, **Attach resource** fires [onAttach] and each row's
/// remove button fires [onRemove].
class ChatChannelResourcesSheet extends StatelessWidget {
  /// Creates the sheet body for [resources].
  const ChatChannelResourcesSheet({
    required this.resources,
    required this.addedByName,
    required this.onSelect,
    this.canManage = false,
    this.onAttach,
    this.onRemove,
    super.key,
  });

  /// The active channel's standing resources controller.
  final ChatResourcesController resources;

  /// Resolves an attacher's display name in the open channel, given a server
  /// fallback name.
  final String Function(int userId, String fallbackName) addedByName;

  /// Opens the tapped resource after an open-time permission check.
  final ValueChanged<ChatChannelResourceItem> onSelect;

  /// Whether the signed-in member may attach and remove standing resources.
  final bool canManage;

  /// Opens the attach picker sheet when [canManage] is true.
  final VoidCallback? onAttach;

  /// Removes a resource by id when [canManage] is true.
  final ValueChanged<String>? onRemove;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: resources,
    builder: (context, _) {
      final error = resources.error;
      return QuarkChannelResourceList(
        resources: resources.items(addedByName: addedByName),
        maxResources: resources.maxResources,
        canManage: canManage,
        isLoading: resources.isLoading,
        error: error == null
            ? null
            : Errors.message(error, 'load channel resources'),
        onAttach: canManage ? onAttach : null,
        onSelect: onSelect,
        onRemove: canManage ? onRemove : null,
      );
    },
  );
}

enum _AttachSourceTab { files, albums }

/// Opens a picker sheet letting a channel manager choose an existing household
/// item from **Files** (any folder, `.qdoc` doc, `.qsheet` sheet, or file) or
/// **Photo albums** to attach as a standing channel resource (#5538).
Future<ChatChannelResourcePayload?> showChatAttachResourceSheet(
  BuildContext context, {
  Future<List<FileNode>> Function(String path)? listFiles,
  Future<List<PhotoAlbum>> Function()? listAlbums,
}) => showQuarkSheet<ChatChannelResourcePayload>(
  context,
  title: 'Attach resource',
  scrollable: false,
  builder: (sheetContext) => ChatAttachResourceSheet(
    listFiles: listFiles,
    listAlbums: listAlbums,
    onPicked: (payload) => Navigator.of(sheetContext).pop(payload),
  ),
);

/// Picker body inside [showChatAttachResourceSheet] (#5538), allowing a
/// manager to browse Files or Photo albums via injectable listing callbacks.
class ChatAttachResourceSheet extends StatefulWidget {
  /// Creates the picker sheet body.
  const ChatAttachResourceSheet({
    required this.onPicked,
    Future<List<FileNode>> Function(String path)? listFiles,
    Future<List<PhotoAlbum>> Function()? listAlbums,
    super.key,
  }) : listFiles = listFiles ?? FilesService.getFiles,
       listAlbums = listAlbums ?? _defaultListAlbums;

  /// Lists Files entries under a relative folder path (`''` for root).
  final Future<List<FileNode>> Function(String path) listFiles;

  /// Lists accessible photo albums.
  final Future<List<PhotoAlbum>> Function() listAlbums;

  /// Called with the selected resource reference payload.
  final ValueChanged<ChatChannelResourcePayload> onPicked;

  static Future<List<PhotoAlbum>> _defaultListAlbums() =>
      AlbumService.listAlbums(tree: true);

  @override
  State<ChatAttachResourceSheet> createState() =>
      _ChatAttachResourceSheetState();
}

class _ChatAttachResourceSheetState extends State<ChatAttachResourceSheet>
    with SafeSetStateMixin {
  _AttachSourceTab _tab = _AttachSourceTab.files;
  String _currentPath = '';
  int _generation = 0;

  List<FileNode> _files = const [];
  bool _loadingFiles = false;
  Object? _filesError;

  List<PhotoAlbum> _albums = const [];
  bool _loadingAlbums = false;
  bool _albumsLoaded = false;
  Object? _albumsError;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFiles(''));
  }

  Future<void> _loadFiles(String path) async {
    final gen = ++_generation;
    setStateSafely(() {
      _currentPath = path;
      _loadingFiles = true;
      _filesError = null;
    });
    try {
      final nodes = List<FileNode>.of(await widget.listFiles(path))
        ..sort((a, b) {
          if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      if (!mounted || gen != _generation) return;
      setStateSafely(() {
        _files = nodes;
        _loadingFiles = false;
      });
    } catch (e) {
      if (!mounted || gen != _generation) return;
      setStateSafely(() {
        _filesError = e;
        _loadingFiles = false;
      });
    }
  }

  Future<void> _loadAlbums() async {
    setStateSafely(() {
      _loadingAlbums = true;
      _albumsError = null;
    });
    try {
      final tree = await widget.listAlbums();
      if (!mounted) return;
      final flat = <PhotoAlbum>[];
      void collect(List<PhotoAlbum> list) {
        for (final a in list) {
          if (!a.isFavorites && !a.isToDo) flat.add(a);
          collect(a.children);
        }
      }

      collect(tree);
      setStateSafely(() {
        _albums = flat;
        _albumsLoaded = true;
        _loadingAlbums = false;
      });
    } catch (e) {
      if (!mounted) return;
      setStateSafely(() {
        _albumsError = e;
        _loadingAlbums = false;
      });
    }
  }

  void _switchTab(_AttachSourceTab next) {
    if (_tab == next) return;
    setStateSafely(() => _tab = next);
    if (next == _AttachSourceTab.albums && !_albumsLoaded && !_loadingAlbums) {
      unawaited(_loadAlbums());
    }
  }

  void _navigateUp() {
    if (_currentPath.isEmpty) return;
    final slash = _currentPath.lastIndexOf('/');
    final parent = slash < 0 ? '' : _currentPath.substring(0, slash);
    unawaited(_loadFiles(parent));
  }

  static IconData _iconForNode(FileNode node) {
    if (node.isDir) return QuarkIcons.folder;
    return switch (fileKindForName(node.name)) {
      FileKind.qdoc => QuarkIcons.edit_document,
      FileKind.qsheet => QuarkIcons.table_chart,
      _ => QuarkIcons.insert_drive_file_outlined,
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacingMd,
            tokens.spacingSm,
            tokens.spacingMd,
            tokens.spacingSm,
          ),
          child: QuarkSegmentedChoice<_AttachSourceTab>(
            segments: const [
              ButtonSegment(
                value: _AttachSourceTab.files,
                label: Text(
                  'Files',
                  key: ValueKey('attach_resource_tab_files'),
                ),
              ),
              ButtonSegment(
                value: _AttachSourceTab.albums,
                label: Text(
                  'Photo albums',
                  key: ValueKey('attach_resource_tab_albums'),
                ),
              ),
            ],
            selected: _tab,
            onChanged: _switchTab,
          ),
        ),
        const QuarkInfoNote(
          text:
              'Attaching a resource puts a link in this channel without '
              'changing who has permission to open the file or album.',
        ),
        Expanded(
          child: _tab == _AttachSourceTab.files
              ? _buildFilesPane(tokens)
              : _buildAlbumsPane(tokens),
        ),
      ],
    );
  }

  Widget _buildFilesPane(QuarkTokens tokens) {
    if (_filesError case final err?) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Text(
          Errors.message(err, 'load files'),
          key: const ValueKey('attach_resource_files_error'),
          style: TextStyle(color: tokens.error),
        ),
      );
    }
    if (_loadingFiles) {
      return const Center(
        child: QuarkLoader(key: ValueKey('attach_resource_files_loading')),
      );
    }
    return ListView(
      children: [
        if (_currentPath.isNotEmpty)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingSm,
              vertical: tokens.spacingXs,
            ),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('attach_resource_files_up'),
                  tooltip: 'Up a folder',
                  icon: const Icon(QuarkIcons.arrow_back),
                  onPressed: _navigateUp,
                ),
                Expanded(
                  child: Text(
                    _currentPath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.secondaryForeground,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('attach_resource_current_folder'),
                  onPressed: () => widget.onPicked(
                    ChatChannelResourcePayload(
                      kind: ChatChannelResourceKind.folder,
                      path: _currentPath,
                      label: _currentPath.split('/').last,
                    ),
                  ),
                  child: const Text('Attach folder'),
                ),
              ],
            ),
          ),
        if (_files.isEmpty)
          const EmptyStateWidget(
            key: ValueKey('attach_resource_files_empty'),
            icon: QuarkIcons.folder_open,
            headline: 'Nothing in this folder',
            subtext: 'Pick another folder or upload files in Files first.',
          )
        else
          for (final node in _files)
            ListTile(
              key: ValueKey('attach_resource_item_${node.apiPath}'),
              leading: Icon(
                _iconForNode(node),
                color: tokens.primary,
                size: 20,
              ),
              title: Text(
                node.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                node.isDir
                    ? 'Folder'
                    : fileKindLabel(fileKindForName(node.name)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
              ),
              trailing: node.isDir
                  ? TextButton(
                      key: ValueKey('attach_resource_folder_${node.apiPath}'),
                      onPressed: () => widget.onPicked(
                        ChatChannelResourcePayload.fromFileNode(node),
                      ),
                      child: const Text('Attach'),
                    )
                  : null,
              onTap: () {
                if (node.isDir) {
                  unawaited(_loadFiles(node.apiPath));
                } else {
                  widget.onPicked(
                    ChatChannelResourcePayload.fromFileNode(node),
                  );
                }
              },
            ),
      ],
    );
  }

  Widget _buildAlbumsPane(QuarkTokens tokens) {
    if (_albumsError case final err?) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Text(
          Errors.message(err, 'load photo albums'),
          key: const ValueKey('attach_resource_albums_error'),
          style: TextStyle(color: tokens.error),
        ),
      );
    }
    if (_loadingAlbums) {
      return const Center(
        child: QuarkLoader(key: ValueKey('attach_resource_albums_loading')),
      );
    }
    if (_albums.isEmpty) {
      return const EmptyStateWidget(
        key: ValueKey('attach_resource_albums_empty'),
        icon: QuarkIcons.photo_album_outlined,
        headline: 'No photo albums yet',
        subtext: 'Create an album in Photos to link it here.',
      );
    }
    return ListView(
      children: [
        for (final album in _albums)
          ListTile(
            key: ValueKey('attach_resource_album_${album.id}'),
            leading: Icon(
              QuarkIcons.photo_album_outlined,
              color: tokens.primary,
              size: 20,
            ),
            title: Text(
              album.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              album.itemCount == 1 ? '1 photo' : '${album.itemCount} photos',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
            ),
            onTap: () =>
                widget.onPicked(ChatChannelResourcePayload.fromAlbum(album)),
          ),
      ],
    );
  }
}
