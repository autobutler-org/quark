import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/file_type_search_bar.dart';
import 'package:quark/widgets/music/classical_composer_list.dart';
import 'package:quark/widgets/music/classical_work_list.dart';
import 'package:quark/widgets/music/music_album_grid.dart';
import 'package:quark/widgets/music/music_artist_list.dart';
import 'package:quark/widgets/music/music_genre_filter.dart';
import 'package:quark/widgets/music/music_genre_list.dart';
import 'package:quark/widgets/music/music_history_sections.dart';
import 'package:quark/widgets/music/music_load_state.dart';
import 'package:quark/widgets/music/music_playlist_list.dart';
import 'package:quark/widgets/music/music_track_list.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything under the Music app bar (#3283, #4371): the search field, then
/// either the search results, or the library in five tabs — Songs, Albums,
/// Artists, Genres, and Playlists. A library with no tracks shows
/// [MusicLibraryEmptyState] instead, "scanning" while the Quark's scan is
/// under way.
///
/// It reads [controller] and changes nothing: every action calls back.
///
/// Key prefixes: `music_search` and `music_search_clear` on the field, from
/// [FileTypeSearchBar]; the package widgets' `music_track_<path>`,
/// `music_album_<albumKey>`, `music_artist_<name>`, `music_genre_<name>`, and
/// `music_playlist_<name>`; [MusicGenreFilter]'s `music_genre_filter`;
/// `music_new_playlist`; `music_empty_upload` on the empty state's upload
/// button; and `music_scan` on the empty state's scan button.
class MusicLibraryBody extends StatelessWidget {
  /// Shows [controller]'s library on [tab].
  const MusicLibraryBody({
    required this.controller,
    required this.loading,
    required this.tab,
    required this.searchController,
    required this.onTabSelected,
    required this.onRetry,
    required this.onTrackTap,
    this.onEditTrackInfo,
    this.onHistoryTrackTap,
    required this.onAlbumTap,
    this.onEditAlbumInfo,
    required this.onArtistTap,
    required this.onGenreTap,
    required this.onClearGenre,
    this.onPlaylistTap,
    this.onCreatePlaylist,
    this.onCreateSmartPlaylist,
    this.onEditSmartPlaylist,
    this.onImportPlaylist,
    this.onExportPlaylist,
    this.onRenamePlaylist,
    this.onDeletePlaylist,
    this.onAddTrackToPlaylist,
    this.onAddAlbumToPlaylist,
    this.onComposerTap,
    this.onWorkTap,
    this.onUpload,
    this.onScan,
    super.key,
  });

  /// The library's state.
  final MusicController controller;

  /// Whether the first listing is still on its way, with nothing to show.
  final bool loading;

  /// The tab to show.
  final MusicTab tab;

  /// The search text, owned by the page.
  final TextEditingController searchController;

  /// Called with the tab picked.
  final ValueChanged<MusicTab> onTabSelected;

  /// Called by the error view's retry button.
  final VoidCallback onRetry;

  /// Called with the song tapped, in a tab or the search results.
  final ValueChanged<MusicTrack> onTrackTap;

  /// Called with the song chosen for "Edit info".
  final ValueChanged<MusicTrack>? onEditTrackInfo;

  /// Called when a song is tapped in a play-history strip, with that strip's
  /// queue. Falls back to [onTrackTap] when null.
  final void Function(MusicTrack track, List<MusicTrack> queue)?
  onHistoryTrackTap;

  /// Called with the key of the album tapped.
  final ValueChanged<String> onAlbumTap;

  /// Called with the album chosen for "Edit info".
  final ValueChanged<MusicAlbum>? onEditAlbumInfo;

  /// Called with the name of the artist tapped.
  final ValueChanged<String> onArtistTap;

  /// Called with the name of the genre tapped.
  final ValueChanged<String> onGenreTap;

  /// Called when the genre filter on Songs is cleared.
  final VoidCallback onClearGenre;

  /// Called with the name of the playlist tapped on the Playlists tab.
  final ValueChanged<String>? onPlaylistTap;

  /// Called when the user taps "New playlist" on the Playlists tab.
  final VoidCallback? onCreatePlaylist;

  /// Called when the user taps "New smart playlist" on the Playlists tab.
  final VoidCallback? onCreateSmartPlaylist;

  /// Called with a smart playlist's name to edit its rules.
  final ValueChanged<String>? onEditSmartPlaylist;

  /// Called when the user taps "Import" on the Playlists tab.
  final VoidCallback? onImportPlaylist;

  /// Called with the playlist name chosen to export.
  final ValueChanged<String>? onExportPlaylist;

  /// Called with the playlist name chosen to rename.
  final ValueChanged<String>? onRenamePlaylist;

  /// Called with the playlist name chosen to delete.
  final ValueChanged<String>? onDeletePlaylist;

  /// Called when "Add to playlist" is picked from a track's context menu.
  final ValueChanged<MusicTrack>? onAddTrackToPlaylist;

  /// Called when "Add to playlist" is picked from an album's context menu.
  final ValueChanged<MusicAlbum>? onAddAlbumToPlaylist;

  /// Called with the composer name tapped on the Composers tab (#2995).
  final ValueChanged<String>? onComposerTap;

  /// Called with the canonical work key tapped on the Works tab (#2995).
  final ValueChanged<String>? onWorkTap;

  /// Starts uploading music from the empty state (#6085). Null hides the
  /// button.
  final VoidCallback? onUpload;

  /// Queues a scan from the empty state. Null, for anyone but an admin,
  /// hides the button.
  final VoidCallback? onScan;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final status = c.status;
    final genre = c.genre;
    final tracksByPath = {for (final t in c.results) t.track.relPath: t.track};
    final showClassical =
        c.hasClassical || tab == MusicTab.composers || tab == MusicTab.works;
    final visibleTabs = <MusicTab>[
      MusicTab.songs,
      MusicTab.albums,
      MusicTab.artists,
      MusicTab.genres,
      MusicTab.playlists,
      if (showClassical) ...[MusicTab.composers, MusicTab.works],
    ];
    final selectedIndex = visibleTabs
        .indexOf(tab)
        .clamp(0, visibleTabs.length - 1);
    return Column(
      children: [
        FileTypeSearchBar(
          controller: searchController,
          hintText: 'Search music…',
          keyPrefix: 'music',
        ),
        Expanded(
          child: c.query.isNotEmpty
              ? SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: MusicSearchResults(
                    query: c.query,
                    isLoading: c.isSearching,
                    error: c.searchError == null
                        ? null
                        : Errors.message(c.searchError, 'search your music'),
                    results: [
                      for (final hit in c.results)
                        MusicSearchResult(
                          track: musicTrackItem(hit.track),
                          // The Quark marks the matched terms in <b>; this
                          // draws plain text.
                          snippet: hit.snippet.replaceAll(RegExp(r'</?b>'), ''),
                        ),
                    ],
                    onTrackTap: (item) {
                      final track = tracksByPath[item.path];
                      if (track != null) onTrackTap(track);
                    },
                  ),
                )
              : MusicLoadState(
                  loading: loading,
                  error: c.error,
                  action: 'load your music',
                  onRetry: onRetry,
                  child:
                      status != null &&
                          status.trackCount == 0 &&
                          c.playlists.isEmpty &&
                          tab != MusicTab.playlists
                      ? CustomScrollView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          slivers: [
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: MusicLibraryEmptyState(
                                isScanning: status.isScanning,
                                onUpload: onUpload,
                                onScan: onScan,
                              ),
                            ),
                          ],
                        )
                      : QuarkTabView(
                          selectedIndex: selectedIndex,
                          onTabSelected: (i) => onTabSelected(visibleTabs[i]),
                          tabs: [
                            QuarkTab(
                              label: 'Songs',
                              child: MusicTrackList(
                                tracks: c.tracks,
                                onTap: onTrackTap,
                                onEditInfo: onEditTrackInfo,
                                onAddToPlaylist: onAddTrackToPlaylist,
                                header: genre != null
                                    ? MusicGenreFilter(
                                        genre: genre,
                                        onClear: onClearGenre,
                                      )
                                    : (c.recentlyPlayed.isNotEmpty ||
                                          c.mostPlayed.isNotEmpty)
                                    ? MusicHistorySections(
                                        recentlyPlayed: c.recentlyPlayed,
                                        mostPlayed: c.mostPlayed,
                                        onTrackTap: (track, queue) =>
                                            onHistoryTrackTap != null
                                            ? onHistoryTrackTap!(track, queue)
                                            : onTrackTap(track),
                                      )
                                    : null,
                              ),
                            ),
                            QuarkTab(
                              label: 'Albums',
                              child: MusicAlbumGrid(
                                albums: c.albums,
                                onTap: onAlbumTap,
                                onEditInfo: onEditAlbumInfo,
                                onAddToPlaylist: onAddAlbumToPlaylist,
                              ),
                            ),
                            QuarkTab(
                              label: 'Artists',
                              child: MusicArtistList(
                                artists: c.artists,
                                onTap: onArtistTap,
                              ),
                            ),
                            QuarkTab(
                              label: 'Genres',
                              child: MusicGenreList(
                                genres: c.genres,
                                onTap: onGenreTap,
                              ),
                            ),
                            QuarkTab(
                              label: 'Playlists',
                              child: MusicPlaylistList(
                                playlists: c.playlists,
                                onTap: (name) => onPlaylistTap?.call(name),
                                onCreate: () => onCreatePlaylist?.call(),
                                onCreateSmartPlaylist: onCreateSmartPlaylist,
                                onEditSmartPlaylist: onEditSmartPlaylist,
                                onImport: onImportPlaylist,
                                onExport: onExportPlaylist,
                                onRename: (name) =>
                                    onRenamePlaylist?.call(name),
                                onDelete: (name) =>
                                    onDeletePlaylist?.call(name),
                              ),
                            ),
                            if (showClassical) ...[
                              QuarkTab(
                                label: 'Composers',
                                child: ClassicalComposerList(
                                  composers: c.composers,
                                  onTap: (name) => onComposerTap?.call(name),
                                ),
                              ),
                              QuarkTab(
                                label: 'Works',
                                child: ClassicalWorkList(
                                  works: c.works,
                                  onTap: (workKey) => onWorkTap?.call(workKey),
                                ),
                              ),
                            ],
                          ],
                        ),
                ),
        ),
      ],
    );
  }
}
