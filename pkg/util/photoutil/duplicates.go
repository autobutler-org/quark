package photoutil

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"log"
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// defaultDuplicateThreshold is the Hamming distance under which two dHashes
	// count as near-duplicates. Hashes of smooth photos get less of it: see
	// nearDuplicateHex.
	defaultDuplicateThreshold = 10
	// maxDuplicateThreshold is the largest threshold a caller may ask for.
	maxDuplicateThreshold = 20
)

// DuplicateGroup represents a group of photos that are exact or near
// duplicates of each other.
type DuplicateGroup struct {
	// Kind is "exact" (identical content hash) or "near" (perceptual hash
	// Hamming distance within the configured threshold).
	Kind string `json:"kind"`
	// Photos is the list of photos in this duplicate group.
	Photos []DuplicateCopy `json:"photos"`
	// MaxDistance is the largest Hamming distance between any two of the
	// group's dHashes, over every photo clustered, including any the caller
	// cannot read. It is 0 for an exact group.
	MaxDistance int `json:"maxDistance"`
}

// DuplicatePhoto is a minimal photo reference inside a duplicate group.
type DuplicatePhoto struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

// DuplicateCopy is one photo in a duplicate group, with what the caller has
// done with it: the confirmation for deleting copies says what a merge
// carries onto the copy that is kept (#4185).
type DuplicateCopy struct {
	DuplicatePhoto
	// Favorite reports whether the caller has favorited this copy.
	Favorite bool `json:"favorite"`
	// AlbumIDs are the caller's albums that hold this copy, smart albums
	// such as Favorites left out.
	AlbumIDs []int64 `json:"albumIds"`
}

// ListDuplicatesParams selects how close two photos must be to be grouped.
type ListDuplicatesParams struct {
	// Ctx bounds the database reads.
	Ctx context.Context
	// Queries reads the stored content and perceptual hashes.
	Queries db.Querier
	// Threshold is the Hamming distance under which two dHashes are grouped.
	// Two hashes with little signal in them must be closer still (#3520).
	Threshold int
	// Access drops the photos the caller cannot read from every group, and
	// with them any group left with fewer than two.
	Access accessutil.Access
	// Visibility drops the caller's archived and private photos the same way:
	// the review covers their library and nothing they set aside (#3499).
	Visibility visibilityutil.View
	// Exists reports whether a photo is still on disk. A photo that is not is
	// left out and its hashes dropped, so a file deleted or moved outside
	// Quark stops showing up. Nil treats every photo as present.
	Exists func(serial, relPath string) bool
}

// ListDuplicatesResult is the set of duplicate groups found.
type ListDuplicatesResult struct {
	Groups []DuplicateGroup
}

// ParseDuplicateThreshold reads the threshold query parameter, falling back to
// the default for anything missing, unparseable, or out of range.
func ParseDuplicateThreshold(raw string) int {
	if raw == "" {
		return defaultDuplicateThreshold
	}
	var t int
	if _, err := fmt.Sscanf(raw, "%d", &t); err == nil && t >= 0 && t <= maxDuplicateThreshold {
		return t
	}
	return defaultDuplicateThreshold
}

// ListDuplicates groups the indexed photos that duplicate each other, each
// photo in at most one group (#1666). Photos with a perceptual dHash are
// clustered first by Hamming distance, identical files included, since they
// share a dHash, and smooth photos held to a tighter distance (#3520); a cluster whose photos all share one SHA-256 is "exact", any
// other "near". Photos with no dHash are then grouped by content hash alone.
// Every exact group comes first, then the near groups, most similar first:
// lowest [DuplicateGroup.MaxDistance] first. Groups otherwise sort by their
// first photo, and the photos in a group by device, then path.
//
// It reads the hashes [StorePhotoHashes] stored: when a thumbnail is
// rendered or uploaded, and for the rest of the library by [BackfillHashes]
// at startup. Trashed photos never appear.
func ListDuplicates(params ListDuplicatesParams) (ListDuplicatesResult, error) {
	present := func(serial, relPath string) bool {
		if storageutil.IsTrashPath(relPath) {
			return false
		}
		if params.Exists == nil || params.Exists(serial, relPath) {
			return true
		}
		if err := params.Queries.DeletePhotoHash(params.Ctx, db.DeletePhotoHashParams{
			DeviceSerial: serial,
			RelPath:      relPath,
		}); err != nil {
			log.Printf("quark: duplicates: drop hashes of missing %q (serial=%q): %v", relPath, serial, err)
		}
		return false
	}
	readable := func(p DuplicatePhoto) bool {
		return params.Access.Check(p.DeviceSerial, p.RelPath, accessutil.Read).Readable &&
			params.Visibility.InLibrary(p.DeviceSerial, p.RelPath)
	}

	nearRows, err := params.Queries.ListNearDuplicates(params.Ctx)
	if err != nil {
		return ListDuplicatesResult{}, fmt.Errorf("failed to list near duplicates: %w", err)
	}
	exactRows, err := params.Queries.ListExactDuplicates(params.Ctx)
	if err != nil {
		return ListDuplicatesResult{}, fmt.Errorf("failed to list exact duplicates: %w", err)
	}

	type candidate struct {
		photo   DuplicatePhoto
		dhash   string
		content string
	}
	var hashed []candidate
	for _, row := range nearRows {
		if !row.Dhash.Valid || !present(row.DeviceSerial, row.RelPath) {
			continue
		}
		hashed = append(hashed, candidate{
			photo:   DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath},
			dhash:   row.Dhash.String,
			content: row.ContentHash.String,
		})
	}

	var groups []DuplicateGroup
	finish := func(members []candidate) {
		// Clustered over every photo, then trimmed to what the caller can
		// read, so a group means the same thing to everyone who can see it.
		var photos []DuplicateCopy
		kind := "exact"
		for _, m := range members {
			if m.content == "" || m.content != members[0].content {
				kind = "near"
			}
			if readable(m.photo) {
				photos = append(photos, DuplicateCopy{DuplicatePhoto: m.photo, AlbumIDs: []int64{}})
			}
		}
		if len(photos) < 2 {
			return
		}
		distance := 0
		if kind == "near" {
			for i, a := range members {
				for _, b := range members[i+1:] {
					distance = max(distance, HammingDistanceHex(a.dhash, b.dhash))
				}
			}
		}
		groups = append(groups, DuplicateGroup{Kind: kind, Photos: photos, MaxDistance: distance})
	}

	// Simple O(n²) cluster detection around a seed. For large libraries a
	// VP-tree or BK-tree would be more efficient, but n is bounded by the
	// photos indexed and this runs rarely.
	clustered := map[DuplicatePhoto]bool{}
	for i, seed := range hashed {
		if clustered[seed.photo] {
			continue
		}
		members := []candidate{seed}
		for _, other := range hashed[i+1:] {
			if clustered[other.photo] {
				continue
			}
			if nearDuplicateHex(seed.dhash, other.dhash, params.Threshold) {
				members = append(members, other)
			}
		}
		if len(members) < 2 {
			continue
		}
		for _, m := range members {
			clustered[m.photo] = true
		}
		finish(members)
	}

	// Identical files that have no dHash, one that could not be decoded, say.
	byContent := map[string][]candidate{}
	var order []string
	for _, row := range exactRows {
		photo := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		if !row.ContentHash.Valid || clustered[photo] || !present(row.DeviceSerial, row.RelPath) {
			continue
		}
		key := row.ContentHash.String
		if _, ok := byContent[key]; !ok {
			order = append(order, key)
		}
		byContent[key] = append(byContent[key], candidate{photo: photo, content: key})
	}
	for _, key := range order {
		if members := byContent[key]; len(members) > 1 {
			finish(members)
		}
	}

	for _, g := range groups {
		slices.SortFunc(g.Photos, compareCopies)
		if err := markCallerRows(params.Ctx, params.Queries, params.Access.Principal().UserID, g.Photos); err != nil {
			return ListDuplicatesResult{}, err
		}
	}
	slices.SortFunc(groups, func(a, b DuplicateGroup) int {
		if a.Kind != b.Kind {
			if a.Kind == "exact" {
				return -1
			}
			return 1
		}
		if c := cmp.Compare(a.MaxDistance, b.MaxDistance); c != 0 {
			return c
		}
		return compareCopies(a.Photos[0], b.Photos[0])
	})
	if groups == nil {
		groups = []DuplicateGroup{}
	}
	return ListDuplicatesResult{Groups: groups}, nil
}

// markCallerRows fills in each copy's Favorite and AlbumIDs for the account
// userID. No account, the system, has none.
func markCallerRows(ctx context.Context, q db.Querier, userID int64, copies []DuplicateCopy) error {
	if userID == 0 {
		return nil
	}
	for i := range copies {
		p := &copies[i]
		favorite, err := q.IsFavorite(ctx, db.IsFavoriteParams{UserID: userID, DeviceSerial: p.DeviceSerial, RelPath: p.RelPath})
		if err != nil {
			return fmt.Errorf("failed to read the favorite on %q: %w", p.RelPath, err)
		}
		p.Favorite = favorite
		albums, err := q.ListAlbumsContainingPhoto(ctx, db.ListAlbumsContainingPhotoParams{
			UserID: userID, DeviceSerial: p.DeviceSerial, RelPath: p.RelPath,
		})
		if err != nil {
			return fmt.Errorf("failed to read the albums holding %q: %w", p.RelPath, err)
		}
		for _, a := range albums {
			// The Favorites album mirrors Favorite.
			if a.SmartType.String == "" {
				p.AlbumIDs = append(p.AlbumIDs, a.ID)
			}
		}
	}
	return nil
}

// compareCopies orders copies by device, then path.
func compareCopies(a, b DuplicateCopy) int {
	return comparePhotos(a.DuplicatePhoto, b.DuplicatePhoto)
}

// comparePhotos orders photos by device, then path.
func comparePhotos(a, b DuplicatePhoto) int {
	if c := strings.Compare(a.DeviceSerial, b.DeviceSerial); c != 0 {
		return c
	}
	return strings.Compare(a.RelPath, b.RelPath)
}

// ExistsIn is a [ListDuplicatesParams.Exists] that stats each photo through
// its device's namespace in registry. Only a photo the namespace reports
// missing is gone, along with every photo on a device with no namespace, as
// one unplugged; any other failure to stat keeps the photo.
func ExistsIn(ctx context.Context, registry vfs.Registry) func(serial, relPath string) bool {
	legacyChecked := false
	return func(serial, relPath string) bool {
		fsys, err := vfs.FilesFS(registry, serial)
		if err != nil {
			return false
		}
		if !legacyChecked && strings.HasSuffix(strings.ToLower(path.Base(path.Dir(relPath))), "_media") &&
			!IsDocumentMedia(ctx, fsys, relPath) {
			legacyChecked = true
			adoptLegacyDocumentMedia(ctx, registry, legacyDocumentSlides(ctx, registry))
		}
		if IsDocumentMedia(ctx, fsys, relPath) {
			return false
		}
		_, err = fsys.Stat(ctx, relPath)
		return !errors.Is(err, vfs.ErrNotFound)
	}
}
