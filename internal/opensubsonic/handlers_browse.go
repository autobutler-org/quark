package opensubsonic

// cspell:ignore albumList2 searchResult3

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"net/http"
	"path"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

const (
	defaultAlbumListSize = 10
	defaultSearchCount   = 20
	maxSearchCount       = 200
)

func (h *handler) handleGetMusicFolders(c *gin.Context) {
	h.writeOK(c, func(r *response) {
		r.MusicFolders = &musicFolders{
			MusicFolder: []musicFolder{{ID: 1, Name: "Quark Music"}},
		}
	})
}

func (h *handler) handleGetIndexes(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	if folderParam := strings.TrimSpace(paramString(c, "musicFolderId")); folderParam != "" && folderParam != "1" {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	ctx := c.Request.Context()
	tracks, err := music.ListCatalogTracks(ctx, h.deps.Database.Db, access)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	var lastModMs int64
	for _, tr := range tracks {
		if ms := tr.Mtime * 1000; ms > lastModMs {
			lastModMs = ms
		}
	}
	if ifModRaw := strings.TrimSpace(paramString(c, "ifModifiedSince")); ifModRaw != "" {
		if ifMod, parseErr := strconv.ParseInt(ifModRaw, 10, 64); parseErr == nil && lastModMs <= ifMod {
			h.writeOK(c, func(r *response) {
				r.Indexes = &indexesBody{
					LastModified:    lastModMs,
					IgnoredArticles: ignoredArticles,
				}
			})
			return
		}
	}

	state, err := h.loadWireState(ctx, access.Principal().UserID, true)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	type topDirKey struct {
		serial string
		name   string
	}
	seenDirs := map[topDirKey]struct{}{}
	var dirs []folderEntry
	var rootChildren []child

	for _, tr := range tracks {
		first, rest, hasSlash := strings.Cut(tr.RelPath, "/")
		if !hasSlash || rest == "" {
			rootChildren = append(rootChildren, trackToChild(tr, "", state))
			continue
		}
		key := topDirKey{serial: tr.Serial, name: first}
		if _, exists := seenDirs[key]; exists {
			continue
		}
		seenDirs[key] = struct{}{}
		displayName := first
		if tr.Serial != "" {
			displayName = tr.Serial + "/" + first
		}
		dirs = append(dirs, folderEntry{
			ID:   dirID(tr.Serial, first),
			Name: displayName,
		})
	}

	slices.SortFunc(dirs, func(a, b folderEntry) int {
		return cmp.Or(
			cmp.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)),
			cmp.Compare(a.ID, b.ID),
		)
	})
	buckets := groupIntoBuckets(dirs, func(e folderEntry) string { return e.Name })
	indexes := make([]folderIndex, 0, len(buckets))
	for _, b := range buckets {
		indexes = append(indexes, folderIndex{Name: b.name, Artist: b.items})
	}

	h.writeOK(c, func(r *response) {
		r.Indexes = &indexesBody{
			LastModified:    lastModMs,
			IgnoredArticles: ignoredArticles,
			Index:           indexes,
			Child:           rootChildren,
		}
	})
}

func (h *handler) handleGetMusicDirectory(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	rawID := strings.TrimSpace(paramString(c, "id"))
	if rawID == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter id is missing")
		return
	}
	serial, relPath, ok := parseDirID(rawID)
	if !ok {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	ctx := c.Request.Context()
	tracks, err := music.ListCatalogTracks(ctx, h.deps.Database.Db, access)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	prefix := relPath + "/"
	subDirs := map[string]struct{}{}
	var directTracks []music.CatalogTrack
	foundAny := false

	for _, tr := range tracks {
		if tr.Serial != serial || !strings.HasPrefix(tr.RelPath, prefix) {
			continue
		}
		foundAny = true
		rest := strings.TrimPrefix(tr.RelPath, prefix)
		if seg, _, hasSlash := strings.Cut(rest, "/"); hasSlash {
			subDirs[seg] = struct{}{}
		} else {
			directTracks = append(directTracks, tr)
		}
	}
	if !foundAny {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	dirNames := make([]string, 0, len(subDirs))
	for name := range subDirs {
		dirNames = append(dirNames, name)
	}
	slices.SortFunc(dirNames, func(a, b string) int {
		return cmp.Compare(strings.ToLower(a), strings.ToLower(b))
	})
	slices.SortFunc(directTracks, func(a, b music.CatalogTrack) int {
		return cmp.Or(
			cmp.Compare(a.DiscNo, b.DiscNo),
			cmp.Compare(a.TrackNo, b.TrackNo),
			cmp.Compare(strings.ToLower(a.Title), strings.ToLower(b.Title)),
			cmp.Compare(a.ID, b.ID),
		)
	})

	thisID := dirID(serial, relPath)
	children := make([]child, 0, len(dirNames)+len(directTracks))
	for _, name := range dirNames {
		childPath := relPath + "/" + name
		children = append(children, child{
			ID:     dirID(serial, childPath),
			Parent: thisID,
			IsDir:  true,
			Title:  name,
		})
	}
	state, err := h.loadWireState(ctx, access.Principal().UserID, true)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	for _, tr := range directTracks {
		children = append(children, trackToChild(tr, thisID, state))
	}

	parentDir := path.Dir(relPath)
	var parentID string
	if parentDir != "." && parentDir != "/" && parentDir != "" {
		parentID = dirID(serial, parentDir)
	}

	h.writeOK(c, func(r *response) {
		r.Directory = &directoryBody{
			ID:     thisID,
			Parent: parentID,
			Name:   path.Base(relPath),
			Child:  children,
		}
	})
}

func (h *handler) handleGetGenres(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	genres, err := music.ListCatalogGenres(c.Request.Context(), h.deps.Database.Db, access)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	entries := make([]genreEntry, 0, len(genres))
	for _, g := range genres {
		entries = append(entries, genreEntry{
			SongCount:  g.SongCount,
			AlbumCount: g.AlbumCount,
			Value:      g.Name,
		})
	}
	h.writeOK(c, func(r *response) {
		r.Genres = &genresBody{Genre: entries}
	})
}

func (h *handler) handleGetArtists(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	if folderParam := strings.TrimSpace(paramString(c, "musicFolderId")); folderParam != "" && folderParam != "1" {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}
	ctx := c.Request.Context()
	artists, err := music.ListCatalogArtists(ctx, h.deps.Database.Db, access)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	state, err := h.loadWireState(ctx, access.Principal().UserID, false)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	wire := make([]artistID3, 0, len(artists))
	for _, a := range artists {
		wire = append(wire, catalogArtistToWire(a, state))
	}
	buckets := groupIntoBuckets(wire, func(a artistID3) string { return a.Name })
	indexes := make([]artistIndexID, 0, len(buckets))
	for _, b := range buckets {
		indexes = append(indexes, artistIndexID{Name: b.name, Artist: b.items})
	}
	h.writeOK(c, func(r *response) {
		r.Artists = &artistsID3{
			IgnoredArticles: ignoredArticles,
			Index:           indexes,
		}
	})
}

func (h *handler) handleGetArtist(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	rawID := strings.TrimSpace(paramString(c, "id"))
	if rawID == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter id is missing")
		return
	}
	targetID, ok := parseArtistID(rawID)
	if !ok {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	ctx := c.Request.Context()
	artists, err := music.ListCatalogArtists(ctx, h.deps.Database.Db, access)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	var matched *music.CatalogArtist
	for i := range artists {
		if artistID(artists[i].Name) == targetID {
			matched = &artists[i]
			break
		}
	}
	if matched == nil {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	albums, err := music.ListAlbumList(music.ListAlbumListParams{
		Ctx:    ctx,
		DB:     h.deps.Database.Db,
		Access: access,
		Type:   music.AlbumListAlphabeticalByName,
		Artist: &matched.Name,
		Limit:  music.MaxAlbumListLimit,
	})
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	state, err := h.loadWireState(ctx, access.Principal().UserID, false)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	out := catalogArtistToWire(*matched, state)
	out.Album = make([]albumID3, 0, len(albums))
	for _, a := range albums {
		out.Album = append(out.Album, catalogAlbumToWire(a, state))
	}
	h.writeOK(c, func(r *response) {
		r.Artist = &out
	})
}

func (h *handler) handleGetAlbumList2(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	listType := music.AlbumListType(strings.TrimSpace(paramString(c, "type")))
	if listType == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter type is missing")
		return
	}

	size := parseBoundedInt(paramString(c, "size"), defaultAlbumListSize, 1, music.MaxAlbumListLimit)
	offset := parseBoundedInt(paramString(c, "offset"), 0, 0, 1_000_000)

	var fromYear, toYear int
	if listType == music.AlbumListByYear {
		fy, err1 := strconv.Atoi(strings.TrimSpace(paramString(c, "fromYear")))
		ty, err2 := strconv.Atoi(strings.TrimSpace(paramString(c, "toYear")))
		if err1 != nil || err2 != nil {
			h.writeError(c, errCodeMissingParam, "Required parameters fromYear and toYear are missing")
			return
		}
		fromYear, toYear = fy, ty
	}

	genre := strings.TrimSpace(paramString(c, "genre"))
	if listType == music.AlbumListByGenre && genre == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter genre is missing")
		return
	}

	ctx := c.Request.Context()
	albums, err := music.ListAlbumList(music.ListAlbumListParams{
		Ctx:      ctx,
		DB:       h.deps.Database.Db,
		Access:   access,
		UserID:   access.Principal().UserID,
		Type:     listType,
		Offset:   offset,
		Limit:    size,
		FromYear: fromYear,
		ToYear:   toYear,
		Genre:    genre,
	})
	if errors.Is(err, music.ErrInvalidSort) {
		h.writeError(c, errCodeGeneric, "Unsupported album list type")
		return
	}
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	state, err := h.loadWireState(ctx, access.Principal().UserID, false)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	wire := make([]albumID3, 0, len(albums))
	for _, a := range albums {
		wire = append(wire, catalogAlbumToWire(a, state))
	}
	h.writeOK(c, func(r *response) {
		r.AlbumList2 = &albumList2{Album: wire}
	})
}

func (h *handler) handleGetAlbum(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	rawID := strings.TrimSpace(paramString(c, "id"))
	if rawID == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter id is missing")
		return
	}
	albumKey, ok := parseAlbumID(rawID)
	if !ok {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	ctx := c.Request.Context()
	album, tracks, found, err := music.GetAlbumByKey(ctx, h.deps.Database.Db, access, albumKey)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	if !found {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}
	state, err := h.loadWireState(ctx, access.Principal().UserID, true)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	wire := catalogAlbumToWire(album, state)
	wire.Song = make([]child, 0, len(tracks))
	parent := albumID(album.AlbumKey)
	for _, tr := range tracks {
		wire.Song = append(wire.Song, trackToChild(tr, parent, state))
	}
	h.writeOK(c, func(r *response) {
		r.Album = &wire
	})
}

func (h *handler) handleGetSong(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	rawID := strings.TrimSpace(paramString(c, "id"))
	if rawID == "" {
		h.writeError(c, errCodeMissingParam, "Required parameter id is missing")
		return
	}
	id, ok := parseTrackID(rawID)
	if !ok {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}

	ctx := c.Request.Context()
	tr, found, err := music.GetTrackByID(ctx, h.deps.Database.Db, access, id)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	if !found {
		h.writeError(c, errCodeNotFound, "The requested data was not found")
		return
	}
	state, err := h.loadWireState(ctx, access.Principal().UserID, true)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	song := trackToChild(tr, albumID(tr.AlbumKey), state)
	h.writeOK(c, func(r *response) {
		r.Song = &song
	})
}

func (h *handler) handleSearch3(c *gin.Context) {
	access, ok := requestAccess(c)
	if !ok {
		h.writeError(c, errCodeWrongAuth, "Wrong username or password")
		return
	}
	params := requestParams(c)
	if _, present := params["query"]; !present {
		h.writeError(c, errCodeMissingParam, "Required parameter query is missing")
		return
	}
	query := params.Get("query")
	if utf8.RuneCountInString(query) > maxSearchQueryRunes {
		h.writeError(c, errCodeGeneric, "Search query is too long")
		return
	}

	credKey := fmt.Sprintf("pw:%d", requestPasswordID(c))
	if !h.deps.SearchLimiter.Allow(credKey) {
		c.Header("Retry-After", "1")
		c.AbortWithStatus(http.StatusTooManyRequests)
		return
	}

	artistCount := parseBoundedInt(params.Get("artistCount"), defaultSearchCount, 0, maxSearchCount)
	artistOffset := parseBoundedInt(params.Get("artistOffset"), 0, 0, 1_000_000)
	albumCount := parseBoundedInt(params.Get("albumCount"), defaultSearchCount, 0, maxSearchCount)
	albumOffset := parseBoundedInt(params.Get("albumOffset"), 0, 0, 1_000_000)
	songCount := parseBoundedInt(params.Get("songCount"), defaultSearchCount, 0, maxSearchCount)
	songOffset := parseBoundedInt(params.Get("songOffset"), 0, 0, 1_000_000)

	ctx := c.Request.Context()
	res, err := music.SearchCatalog(music.SearchCatalogParams{
		Ctx:          ctx,
		DB:           h.deps.Database.Db,
		Access:       access,
		Query:        query,
		ArtistCount:  artistCount,
		ArtistOffset: artistOffset,
		AlbumCount:   albumCount,
		AlbumOffset:  albumOffset,
		SongCount:    songCount,
		SongOffset:   songOffset,
	})
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	state, err := h.loadWireState(ctx, access.Principal().UserID, len(res.Songs) > 0)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}

	out := &searchResult3{}
	for _, a := range res.Artists {
		out.Artist = append(out.Artist, catalogArtistToWire(a, state))
	}
	for _, a := range res.Albums {
		out.Album = append(out.Album, catalogAlbumToWire(a, state))
	}
	for _, tr := range res.Songs {
		out.Song = append(out.Song, trackToChild(tr, albumID(tr.AlbumKey), state))
	}

	h.writeOK(c, func(r *response) {
		r.SearchResult3 = out
	})
}

type wireState struct {
	stats map[music.TrackLocation]music.TrackPlayStat
	music *music.UserMusicState
}

func (h *handler) loadWireState(ctx context.Context, userID int64, wantStats bool) (*wireState, error) {
	userState, err := music.GetUserMusicState(ctx, h.deps.Database.Db, userID)
	if err != nil {
		return nil, err
	}
	var stats map[music.TrackLocation]music.TrackPlayStat
	if wantStats {
		stats, err = music.GetTrackPlayStats(ctx, h.deps.Database.Db, userID)
		if err != nil {
			return nil, err
		}
	}
	return &wireState{stats: stats, music: userState}, nil
}

func catalogArtistToWire(a music.CatalogArtist, state *wireState) artistID3 {
	out := artistID3{
		ID:         artistID(a.Name),
		Name:       a.Name,
		CoverArt:   coverIDForTrack(a.CoverTrackID),
		AlbumCount: a.AlbumCount,
	}
	if state != nil && state.music != nil {
		if ts, ok := state.music.ArtistStarred(a.Name); ok {
			out.Starred = ts.UTC().Format(time.RFC3339)
		}
		out.UserRating = state.music.ArtistRating(a.Name)
	}
	return out
}

func catalogAlbumToWire(a music.CatalogAlbum, state *wireState) albumID3 {
	var created string
	if a.Created > 0 {
		created = time.Unix(a.Created, 0).UTC().Format(time.RFC3339)
	}
	out := albumID3{
		ID:        albumID(a.AlbumKey),
		Name:      a.Title,
		Artist:    a.AlbumArtist,
		ArtistID:  artistID(a.AlbumArtist),
		CoverArt:  coverIDForTrack(a.CoverTrackID),
		SongCount: a.TrackCount,
		Duration:  a.DurationMs / 1000,
		Created:   created,
		Year:      a.Year,
		Genre:     a.Genre,
	}
	if state != nil && state.music != nil {
		if ts, ok := state.music.AlbumStarred(a.AlbumKey); ok {
			out.Starred = ts.UTC().Format(time.RFC3339)
		}
		out.UserRating = state.music.AlbumRating(a.AlbumKey)
	}
	return out
}

func trackToChild(tr music.CatalogTrack, parent string, state *wireState) child {
	ext := path.Ext(tr.RelPath)
	displayPath := tr.RelPath
	if tr.Serial != "" {
		displayPath = tr.Serial + "/" + tr.RelPath
	}
	var created string
	if tr.Mtime > 0 {
		created = time.Unix(tr.Mtime, 0).UTC().Format(time.RFC3339)
	}
	var bitRate int
	if tr.DurationMs > 0 && tr.Size > 0 {
		bitRate = int((tr.Size * 8) / tr.DurationMs)
	}
	var coverArt string
	if tr.HasCover {
		coverArt = coverIDForTrack(tr.ID)
	}
	out := child{
		ID:          trackID(tr.ID),
		Parent:      parent,
		IsDir:       false,
		Title:       tr.Title,
		Album:       tr.Album,
		Artist:      cmp.Or(tr.Artist, tr.AlbumArtist),
		Track:       tr.TrackNo,
		DiscNumber:  tr.DiscNo,
		Year:        tr.Year,
		Genre:       tr.Genre,
		CoverArt:    coverArt,
		Size:        tr.Size,
		ContentType: storageutil.AudioMIMETypeFromExtension(ext),
		Suffix:      strings.TrimPrefix(strings.ToLower(ext), "."),
		Duration:    tr.DurationMs / 1000,
		BitRate:     bitRate,
		Path:        displayPath,
		Created:     created,
		AlbumID:     albumID(tr.AlbumKey),
		ArtistID:    artistID(tr.AlbumArtist),
		Type:        "music",
		MediaType:   "song",
	}
	if state != nil {
		if len(state.stats) > 0 {
			if st, ok := state.stats[music.TrackLocation{Serial: tr.Serial, RelPath: tr.RelPath}]; ok {
				out.PlayCount = st.PlayCount
				if !st.LastPlayedAt.IsZero() {
					out.Played = st.LastPlayedAt.UTC().Format(time.RFC3339)
				}
			}
		}
		if state.music != nil {
			if ts, ok := state.music.TrackStarred(tr.Serial, tr.RelPath); ok {
				out.Starred = ts.UTC().Format(time.RFC3339)
			}
			out.UserRating = state.music.TrackRating(tr.Serial, tr.RelPath)
		}
	}
	return out
}

type indexGroup[T any] struct {
	name  string
	items []T
}

func groupIntoBuckets[T any](items []T, label func(T) string) []indexGroup[T] {
	byName := map[string][]T{}
	for _, item := range items {
		b := indexBucket(label(item))
		byName[b] = append(byName[b], item)
	}
	keys := make([]string, 0, len(byName))
	for k := range byName {
		keys = append(keys, k)
	}
	slices.SortFunc(keys, func(a, b string) int {
		if a == "#" && b != "#" {
			return 1
		}
		if b == "#" && a != "#" {
			return -1
		}
		return cmp.Compare(a, b)
	})
	out := make([]indexGroup[T], 0, len(keys))
	for _, k := range keys {
		out = append(out, indexGroup[T]{name: k, items: byName[k]})
	}
	return out
}

func parseBoundedInt(raw string, def, minVal, maxVal int) int {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return def
	}
	n, err := strconv.Atoi(trimmed)
	if err != nil {
		return def
	}
	if n < minVal {
		return minVal
	}
	if n > maxVal {
		return maxVal
	}
	return n
}
