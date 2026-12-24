package music

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// MusicItemKind identifies which music entity a favorite or rating targets.
type MusicItemKind string

const (
	MusicItemTrack  MusicItemKind = "track"
	MusicItemAlbum  MusicItemKind = "album"
	MusicItemArtist MusicItemKind = "artist"
)

var (
	// ErrInvalidItemKind is returned when an unknown MusicItemKind is passed.
	ErrInvalidItemKind = errors.New("music: invalid item kind")
	// ErrInvalidItemKey is returned when a favorite or rating target key is empty.
	ErrInvalidItemKey = errors.New("music: invalid item key")
	// ErrInvalidRating is returned when a rating is outside 0..5.
	ErrInvalidRating = errors.New("music: rating must be between 0 and 5")
)

// UserMusicState holds one account's favorites (stars) and 1-5 ratings for
// fast decoration of OpenSubsonic catalog responses.
type UserMusicState struct {
	StarredTracks  map[TrackLocation]time.Time
	StarredAlbums  map[string]time.Time
	StarredArtists map[string]time.Time
	TrackRatings   map[TrackLocation]int
	AlbumRatings   map[string]int
	ArtistRatings  map[string]int
}

// TrackStarred reports whether (serial, relPath) is starred by the user.
func (s *UserMusicState) TrackStarred(serial, relPath string) (time.Time, bool) {
	if s == nil {
		return time.Time{}, false
	}
	t, ok := s.StarredTracks[TrackLocation{Serial: serial, RelPath: relPath}]
	return t, ok
}

// AlbumStarred reports whether albumKey is starred by the user.
func (s *UserMusicState) AlbumStarred(albumKey string) (time.Time, bool) {
	if s == nil {
		return time.Time{}, false
	}
	t, ok := s.StarredAlbums[albumKey]
	return t, ok
}

// ArtistStarred reports whether artist name (matched case-insensitively) is starred.
func (s *UserMusicState) ArtistStarred(name string) (time.Time, bool) {
	if s == nil {
		return time.Time{}, false
	}
	t, ok := s.StarredArtists[sqlLower(name)]
	return t, ok
}

// TrackRating returns the user's 1-5 rating for (serial, relPath), or 0 when unrated.
func (s *UserMusicState) TrackRating(serial, relPath string) int {
	if s == nil {
		return 0
	}
	return s.TrackRatings[TrackLocation{Serial: serial, RelPath: relPath}]
}

// AlbumRating returns the user's 1-5 rating for albumKey, or 0 when unrated.
func (s *UserMusicState) AlbumRating(albumKey string) int {
	if s == nil {
		return 0
	}
	return s.AlbumRatings[albumKey]
}

// ArtistRating returns the user's 1-5 rating for artist name, or 0 when unrated.
func (s *UserMusicState) ArtistRating(name string) int {
	if s == nil {
		return 0
	}
	return s.ArtistRatings[sqlLower(name)]
}

func normalizeItemTarget(kind MusicItemKind, serial, itemKey string) (string, string, error) {
	switch kind {
	case MusicItemTrack:
		clean := accessutil.Canonical(itemKey)
		if clean == "" {
			return "", "", ErrInvalidItemKey
		}
		return serial, clean, nil
	case MusicItemAlbum:
		clean := strings.TrimSpace(itemKey)
		if clean == "" {
			return "", "", ErrInvalidItemKey
		}
		return "", clean, nil
	case MusicItemArtist:
		clean := sqlLower(strings.TrimSpace(itemKey))
		if clean == "" {
			return "", "", ErrInvalidItemKey
		}
		return "", clean, nil
	default:
		return "", "", ErrInvalidItemKind
	}
}

// MusicItemTargetParams identifies a user and one music item for star/unstar.
type MusicItemTargetParams struct {
	Ctx       context.Context
	DB        *sql.DB
	UserID    int64
	Kind      MusicItemKind
	Serial    string
	ItemKey   string
	StarredAt time.Time
}

// StarMusicItem records a per-user favorite on a track, album, or artist.
// Re-starring an already-starred item is idempotent and preserves the original
// starred timestamp.
func StarMusicItem(params MusicItemTargetParams) error {
	serial, key, err := normalizeItemTarget(params.Kind, params.Serial, params.ItemKey)
	if err != nil {
		return err
	}
	starredAt := params.StarredAt
	if starredAt.IsZero() {
		starredAt = time.Now().UTC()
	} else {
		starredAt = starredAt.UTC()
	}
	return db.NewQueries(params.DB).StarMusicItem(params.Ctx, db.StarMusicItemParams{
		UserID:    params.UserID,
		ItemKind:  string(params.Kind),
		Serial:    serial,
		ItemKey:   key,
		StarredAt: starredAt,
	})
}

// UnstarMusicItem removes a per-user favorite on a track, album, or artist.
func UnstarMusicItem(params MusicItemTargetParams) error {
	serial, key, err := normalizeItemTarget(params.Kind, params.Serial, params.ItemKey)
	if err != nil {
		return err
	}
	return db.NewQueries(params.DB).UnstarMusicItem(params.Ctx, db.UnstarMusicItemParams{
		UserID:   params.UserID,
		ItemKind: string(params.Kind),
		Serial:   serial,
		ItemKey:  key,
	})
}

// SetMusicRatingParams sets or clears a user's 1-5 rating on a music item.
type SetMusicRatingParams struct {
	Ctx       context.Context
	DB        *sql.DB
	UserID    int64
	Kind      MusicItemKind
	Serial    string
	ItemKey   string
	Rating    int
	UpdatedAt time.Time
}

// SetMusicItemRating stores a 1-5 rating for (UserID, Kind, Serial, ItemKey),
// or deletes the rating when Rating == 0.
func SetMusicItemRating(params SetMusicRatingParams) error {
	if params.Rating < 0 || params.Rating > 5 {
		return ErrInvalidRating
	}
	serial, key, err := normalizeItemTarget(params.Kind, params.Serial, params.ItemKey)
	if err != nil {
		return err
	}
	q := db.NewQueries(params.DB)
	if params.Rating == 0 {
		return q.DeleteMusicRating(params.Ctx, db.DeleteMusicRatingParams{
			UserID:   params.UserID,
			ItemKind: string(params.Kind),
			Serial:   serial,
			ItemKey:  key,
		})
	}
	updatedAt := params.UpdatedAt
	if updatedAt.IsZero() {
		updatedAt = time.Now().UTC()
	} else {
		updatedAt = updatedAt.UTC()
	}
	return q.UpsertMusicRating(params.Ctx, db.UpsertMusicRatingParams{
		UserID:    params.UserID,
		ItemKind:  string(params.Kind),
		Serial:    serial,
		ItemKey:   key,
		Rating:    int64(params.Rating),
		UpdatedAt: updatedAt,
	})
}

// GetUserMusicState loads all favorites and ratings belonging to userID.
func GetUserMusicState(ctx context.Context, sqlDB *sql.DB, userID int64) (*UserMusicState, error) {
	state := &UserMusicState{
		StarredTracks:  map[TrackLocation]time.Time{},
		StarredAlbums:  map[string]time.Time{},
		StarredArtists: map[string]time.Time{},
		TrackRatings:   map[TrackLocation]int{},
		AlbumRatings:   map[string]int{},
		ArtistRatings:  map[string]int{},
	}
	if userID <= 0 {
		return state, nil
	}
	q := db.NewQueries(sqlDB)
	favorites, err := q.ListMusicFavoritesByUser(ctx, userID)
	if err != nil {
		return nil, err
	}
	for _, f := range favorites {
		ts := f.StarredAt.UTC()
		switch MusicItemKind(f.ItemKind) {
		case MusicItemTrack:
			state.StarredTracks[TrackLocation{Serial: f.Serial, RelPath: f.ItemKey}] = ts
		case MusicItemAlbum:
			state.StarredAlbums[f.ItemKey] = ts
		case MusicItemArtist:
			state.StarredArtists[f.ItemKey] = ts
		}
	}
	ratings, err := q.ListMusicRatingsByUser(ctx, userID)
	if err != nil {
		return nil, err
	}
	for _, r := range ratings {
		val := int(r.Rating)
		switch MusicItemKind(r.ItemKind) {
		case MusicItemTrack:
			state.TrackRatings[TrackLocation{Serial: r.Serial, RelPath: r.ItemKey}] = val
		case MusicItemAlbum:
			state.AlbumRatings[r.ItemKey] = val
		case MusicItemArtist:
			state.ArtistRatings[r.ItemKey] = val
		}
	}
	return state, nil
}

// StarredCatalog holds one account's readable starred artists, albums, and
// songs ordered most-recently-starred first.
type StarredCatalog struct {
	Artists []CatalogArtist
	Albums  []CatalogAlbum
	Songs   []CatalogTrack
}

// ListStarredCatalog returns every starred artist, album, and song for userID
// that is still indexed and readable by access, along with the user's loaded
// UserMusicState for wire decoration.
func ListStarredCatalog(ctx context.Context, sqlDB *sql.DB, access accessutil.Access, userID int64) (StarredCatalog, *UserMusicState, error) {
	if userID == 0 {
		userID = access.Principal().UserID
	}
	state, err := GetUserMusicState(ctx, sqlDB, userID)
	if err != nil {
		return StarredCatalog{}, nil, err
	}

	var out StarredCatalog
	if len(state.StarredArtists) > 0 {
		artists, err := ListCatalogArtists(ctx, sqlDB, access)
		if err != nil {
			return StarredCatalog{}, nil, err
		}
		for _, a := range artists {
			if _, ok := state.ArtistStarred(a.Name); ok {
				out.Artists = append(out.Artists, a)
			}
		}
		slices.SortFunc(out.Artists, func(a, b CatalogArtist) int {
			ta, _ := state.ArtistStarred(a.Name)
			tb, _ := state.ArtistStarred(b.Name)
			if !ta.Equal(tb) {
				if ta.After(tb) {
					return -1
				}
				return 1
			}
			return cmp.Compare(sqlLower(a.Name), sqlLower(b.Name))
		})
	}

	if len(state.StarredAlbums) > 0 {
		albums, err := collectReadableAlbums(ctx, sqlDB, access, nil, nil, nil)
		if err != nil {
			return StarredCatalog{}, nil, err
		}
		for _, a := range albums {
			if _, ok := state.AlbumStarred(a.AlbumKey); ok {
				out.Albums = append(out.Albums, a)
			}
		}
		slices.SortFunc(out.Albums, func(a, b CatalogAlbum) int {
			ta, _ := state.AlbumStarred(a.AlbumKey)
			tb, _ := state.AlbumStarred(b.AlbumKey)
			if !ta.Equal(tb) {
				if ta.After(tb) {
					return -1
				}
				return 1
			}
			return cmp.Or(
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	}

	if len(state.StarredTracks) > 0 {
		tracks, err := ListCatalogTracks(ctx, sqlDB, access)
		if err != nil {
			return StarredCatalog{}, nil, err
		}
		for _, tr := range tracks {
			if _, ok := state.TrackStarred(tr.Serial, tr.RelPath); ok {
				out.Songs = append(out.Songs, tr)
			}
		}
		slices.SortFunc(out.Songs, func(a, b CatalogTrack) int {
			ta, _ := state.TrackStarred(a.Serial, a.RelPath)
			tb, _ := state.TrackStarred(b.Serial, b.RelPath)
			if !ta.Equal(tb) {
				if ta.After(tb) {
					return -1
				}
				return 1
			}
			return cmp.Compare(a.ID, b.ID)
		})
	}

	return out, state, nil
}
