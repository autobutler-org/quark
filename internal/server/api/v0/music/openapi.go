package v0_music

import (
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /music/albums": {
		Summary:     "List music albums",
		Description: "Returns a page of albums ordered by album artist and title, and how many there are. An album is listed when the caller can read one of its tracks, and its counts, year and cover come from those tracks alone. coverSerial and coverPath name the track to ask the thumbnail endpoint for.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "artist", In: "query", Description: "Keep one album artist's albums, compared without case; empty names the untagged artist"},
			{Name: "offset", In: "query", Type: "integer", Description: "Albums to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: AlbumsResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/artists": {
		Summary:     "List music artists",
		Description: "Returns a page of album artists by name, and how many there are, counted over the tracks the caller can read.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "offset", In: "query", Type: "integer", Description: "Artists to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: ArtistsResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/genres": {
		Summary:     "List music genres",
		Description: "Returns every genre by name, counted over the tracks the caller can read.",
		Tags:        []string{"music"},
		Response:    GenresResponse{},
		Errors:      []int{500},
	},
	"POST /music/rescan": {
		Summary:        "Rescan the music library",
		Description:    "Queues a full scan of every device, which reads each changed audio file and drops the tracks whose files are gone. Its progress shows as a music_rescan job. Admin only.",
		Tags:           []string{"music"},
		ResponseStatus: 202,
		Response:       jobutil.Job{},
		Errors:         []int{403, 500},
	},
	"GET /music/search": {
		Summary:     "Search the music library",
		Description: "Matches the query against title, artist, album artist, album and genre, best ranked first, and returns only tracks the caller can read. The snippet is tag text with the matched terms in <b>\u2026</b>; escape it before rendering it as HTML.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "q", In: "query", Required: true, Description: "Search text; FTS5 column filters such as artist:nina pass through"},
			{Name: "limit", In: "query", Type: "integer", Description: "Most results: 50 when absent, at most 200"},
		},
		Response: SearchResponse{},
		Errors:   []int{400, 500},
	},
	"GET /music/status": {
		Summary:     "Get the music library's status",
		Description: "Returns how many tracks the caller can read, when the last full scan finished, and the scan pending or running now, so an empty Music page can say \"scanning\" rather than \"no music\".",
		Tags:        []string{"music"},
		Response:    musicutil.StatusResult{},
		Errors:      []int{500},
	},
	"GET /music/tracks": {
		Summary:     "List music tracks",
		Description: "Returns a sorted page of the tracks the caller can read, and how many there are. The default order is album order: album artist, album, disc, track; every sort breaks ties that way.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "albumKey", In: "query", Description: "Keep one album's tracks"},
			{Name: "artist", In: "query", Description: "Keep one album artist's tracks, compared without case; empty names the untagged artist"},
			{Name: "genre", In: "query", Description: "Keep one genre's tracks, compared without case; empty names the untagged genre"},
			{Name: "sort", In: "query", Description: "Sort key; album order when absent", Enum: []string{"title", "artist", "album", "added", "year"}},
			{Name: "order", In: "query", Description: "Sort direction", Enum: []string{"asc", "desc"}},
			{Name: "offset", In: "query", Type: "integer", Description: "Tracks to skip"},
			{Name: "limit", In: "query", Type: "integer", Description: "Page size: 50 when absent, at most 200"},
		},
		Response: TracksResponse{},
		Errors:   []int{400, 500},
	},
}
