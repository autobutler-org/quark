import 'package:material_ui/material_ui.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/music/playlist_name_dialog.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the "Add to playlist" dialog for [tracks] and shows snackbar feedback
/// naming the playlist they were added to.
Future<bool> showAddToPlaylistDialog(
  BuildContext context, {
  required List<MusicPlaylistTrackRef> tracks,
  required String label,
  Future<List<MusicPlaylistSummary>> Function() listPlaylists =
      MusicService.listPlaylists,
  Future<MusicPlaylist> Function(
        String name, {
        List<MusicPlaylistTrackRef>? tracks,
      })
      createPlaylist =
      MusicService.createPlaylist,
  Future<MusicPlaylist> Function(
        String name,
        List<MusicPlaylistTrackRef> tracks,
      )
      addTracks =
      MusicService.addTracksToPlaylist,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final chosen = await showDialog<String>(
    context: context,
    builder: (_) => AddToPlaylistDialog(
      tracks: tracks,
      listPlaylists: listPlaylists,
      createPlaylist: createPlaylist,
      addTracks: addTracks,
    ),
  );
  if (chosen == null) return false;
  messenger.showSnackBar(SnackBar(content: Text('Added $label to $chosen')));
  return true;
}

/// Convenience helper for adding a single [track] to a playlist.
Future<bool> showAddTrackToPlaylist(
  BuildContext context,
  MusicTrack track, {
  Future<List<MusicPlaylistSummary>> Function() listPlaylists =
      MusicService.listPlaylists,
  Future<MusicPlaylist> Function(
        String name, {
        List<MusicPlaylistTrackRef>? tracks,
      })
      createPlaylist =
      MusicService.createPlaylist,
  Future<MusicPlaylist> Function(
        String name,
        List<MusicPlaylistTrackRef> tracks,
      )
      addTracks =
      MusicService.addTracksToPlaylist,
}) => showAddToPlaylistDialog(
  context,
  tracks: [(serial: track.serial, relPath: track.relPath)],
  label: track.title,
  listPlaylists: listPlaylists,
  createPlaylist: createPlaylist,
  addTracks: addTracks,
);

/// Fetches the tracks of [albumKey] and opens [showAddToPlaylistDialog] for
/// all of them in album order.
Future<bool> showAddAlbumToPlaylist(
  BuildContext context, {
  required String albumKey,
  required String albumTitle,
  Future<List<MusicTrack>> Function(String albumKey) listAlbumTracks =
      MusicService.listAlbumTracks,
  Future<List<MusicPlaylistSummary>> Function() listPlaylists =
      MusicService.listPlaylists,
  Future<MusicPlaylist> Function(
        String name, {
        List<MusicPlaylistTrackRef>? tracks,
      })
      createPlaylist =
      MusicService.createPlaylist,
  Future<MusicPlaylist> Function(
        String name,
        List<MusicPlaylistTrackRef> tracks,
      )
      addTracks =
      MusicService.addTracksToPlaylist,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  List<MusicTrack> albumTracks;
  try {
    albumTracks = await listAlbumTracks(albumKey);
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(Errors.message(e, 'load the album'))),
    );
    return false;
  }
  if (!context.mounted || albumTracks.isEmpty) return false;
  return showAddToPlaylistDialog(
    context,
    tracks: [
      for (final t in albumTracks) (serial: t.serial, relPath: t.relPath),
    ],
    label: albumTitle.isEmpty ? 'album' : albumTitle,
    listPlaylists: listPlaylists,
    createPlaylist: createPlaylist,
    addTracks: addTracks,
  );
}

/// Dialog listing the signed-in user's playlists to add [tracks] to, plus a
/// "New playlist" option that creates and populates a playlist in one step.
///
/// Key prefixes: `music_add_to_playlist_new` and
/// `music_add_to_playlist_item_<name>`.
class AddToPlaylistDialog extends StatefulWidget {
  /// Creates a picker dialog for [tracks].
  const AddToPlaylistDialog({
    required this.tracks,
    this.listPlaylists = MusicService.listPlaylists,
    this.createPlaylist = MusicService.createPlaylist,
    this.addTracks = MusicService.addTracksToPlaylist,
    super.key,
  });

  /// Tracks to append or seed into the selected playlist.
  final List<MusicPlaylistTrackRef> tracks;

  /// Lists the user's playlists.
  final Future<List<MusicPlaylistSummary>> Function() listPlaylists;

  /// Creates a new playlist with initial tracks.
  final Future<MusicPlaylist> Function(
    String name, {
    List<MusicPlaylistTrackRef>? tracks,
  })
  createPlaylist;

  /// Appends tracks to an existing playlist.
  final Future<MusicPlaylist> Function(
    String name,
    List<MusicPlaylistTrackRef> tracks,
  )
  addTracks;

  @override
  State<AddToPlaylistDialog> createState() => _AddToPlaylistDialogState();
}

class _AddToPlaylistDialogState extends State<AddToPlaylistDialog> {
  List<MusicPlaylistSummary>? _playlists;
  Object? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final list = await widget.listPlaylists();
      if (!mounted) return;
      setState(() => _playlists = list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  Future<void> _pickExisting(String name) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.addTracks(name, widget.tracks);
      if (!mounted) return;
      Navigator.of(context).pop(name);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e;
      });
    }
  }

  Future<void> _createAndAdd() async {
    if (_busy) return;
    final name = await showPlaylistNameDialog(
      context,
      title: 'New playlist',
      submitLabel: 'Create',
    );
    if (name == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final created = await widget.createPlaylist(name, tracks: widget.tracks);
      if (!mounted) return;
      Navigator.of(context).pop(created.name);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final playlists = _playlists;
    return AlertDialog(
      title: const Text('Add to playlist'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null)
                Padding(
                  padding: EdgeInsets.only(bottom: tokens.spacingSm),
                  child: Text(
                    Errors.playlist(_error, 'update the playlist'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ListTile(
                key: const ValueKey('music_add_to_playlist_new'),
                leading: const Icon(QuarkIcons.add),
                title: const Text('New playlist'),
                enabled: !_busy,
                onTap: _createAndAdd,
              ),
              const Divider(height: 1),
              if (playlists == null && _error == null)
                Padding(
                  padding: EdgeInsets.all(tokens.spacingMd),
                  child: const Center(child: QuarkLoader(size: 20)),
                )
              else if (playlists != null && playlists.isEmpty)
                Padding(
                  padding: EdgeInsets.all(tokens.spacingMd),
                  child: Text(
                    'No playlists yet.',
                    style: TextStyle(color: tokens.mutedForeground),
                  ),
                )
              else if (playlists != null)
                for (final playlist in playlists)
                  ListTile(
                    key: ValueKey(
                      'music_add_to_playlist_item_${playlist.name}',
                    ),
                    leading: const Icon(QuarkIcons.queue_music),
                    title: Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${playlist.trackCount} '
                      '${playlist.trackCount == 1 ? 'track' : 'tracks'}',
                    ),
                    enabled: !_busy,
                    onTap: () => _pickExisting(playlist.name),
                  ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
