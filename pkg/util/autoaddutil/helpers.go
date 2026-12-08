package autoaddutil

import (
	"errors"
	"fmt"
	"math"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// collectionRules is the rule as a collection's rules, so the two kinds of
// album read dates and folders the same way.
func (r Rule) collectionRules() collectionutil.Rules {
	rules := collectionutil.Rules{Folders: r.Folders}
	if r.From != "" || r.To != "" {
		rules.Dates = &collectionutil.DateRule{Field: collectionutil.DateTaken, From: r.From, To: r.To}
	}
	return rules
}

// ruleFrom reads back what collectionRules wrote.
func ruleFrom(rules collectionutil.Rules) Rule {
	rule := Rule{Folders: rules.Folders}
	if rules.Dates != nil {
		rule.From, rule.To = rules.Dates.From, rules.Dates.To
	}
	return rule
}

// fills reports whether an event of kind can bring the rules a new photo:
// a file arriving, a folder restored or extracted, a move into a folder a
// rule names, or dropped events.
func fills(kind eventbus.EventKind) bool {
	switch kind {
	case eventbus.EventUpload, eventbus.EventNewFolder, eventbus.EventMove, eventbus.EventResync:
		return true
	}
	return false
}

// fillAlbum runs one album's rule as its owner, and answers how many photos
// it added.
func fillAlbum(params FillParams, album db.PhotoAlbum) (int, error) {
	rule, err := Decode(album.AutoAdd)
	if err != nil || rule == nil {
		return 0, err
	}
	owner := album.UserID.Int64
	if owner == 0 {
		// An album with no owner predates per-account albums (#1912) and is
		// no one's to fill: LoadCreator would answer System, which reads
		// everything.
		return 0, nil
	}
	loaded, err := accessutil.LoadCreator(accessutil.LoadCreatorParams{
		Ctx: params.Ctx, Database: params.Database, Storage: params.Storage, UserID: owner,
	})
	if errors.Is(err, accessutil.ErrCreatorInactive) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("load the owner's access: %w", err)
	}
	view, err := visibilityutil.Load(visibilityutil.LoadParams{
		Ctx: params.Ctx, Queries: params.Database.Queries, UserID: owner,
	})
	if err != nil {
		return 0, err
	}
	held := map[photoutil.DuplicatePhoto]bool{}
	items, err := params.Database.Queries.ListAlbumItems(params.Ctx, album.ID)
	if err != nil {
		return 0, fmt.Errorf("list album items: %w", err)
	}
	for _, item := range items {
		held[photoutil.DuplicatePhoto{DeviceSerial: item.DeviceSerial, RelPath: accessutil.Canonical(item.RelPath)}] = true
	}
	var folders *photoutil.FolderFilter
	if len(rule.Folders) > 0 {
		folders = &photoutil.FolderFilter{Mode: photoutil.FolderModeInclude, Folders: rule.Folders}
		folders.Normalize()
	}
	needsDates := rule.From != "" || rule.To != ""
	sortBy := photoutil.SortAdded
	if needsDates {
		// SortTaken reads capture dates the listing has not read yet, so a
		// photo just backed up is judged by the day it was taken.
		sortBy = photoutil.SortTaken
	}
	listParams := photoutil.ListPhotosParams{
		Ctx:           params.Ctx,
		Registry:      params.Registry,
		Access:        loaded.Access,
		Sort:          sortBy,
		Queries:       params.Database.Queries,
		Limit:         math.MaxInt,
		Index:         params.Index,
		IncludeVideos: true,
		Visibility:    view.View,
		Collection:    visibilityutil.CollectionLibrary,
		Folders:       folders,
		SkipDurations: true,
	}
	var listed photoutil.ListPhotosResult
	prevPending := math.MaxInt
	for {
		if err := params.Ctx.Err(); err != nil {
			return 0, err
		}
		listed, err = photoutil.ListPhotos(listParams)
		if err != nil {
			return 0, fmt.Errorf("list photos: %w", err)
		}
		if !needsDates || listed.PendingDates == 0 || listed.PendingDates >= prevPending {
			break
		}
		prevPending = listed.PendingDates
	}
	matcher := collectionutil.NewMatcher(rule.collectionRules())
	added := 0
	for _, photo := range listed.Photos {
		relPath := accessutil.Canonical(photo.RelPath)
		if held[photoutil.DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: relPath}] {
			continue
		}
		candidate := collectionutil.Photo{Serial: photo.Serial, RelPath: relPath, Added: time.Unix(photo.MTime, 0).UTC()}
		if photo.TakenAt != 0 {
			candidate.Taken = time.Unix(photo.TakenAt, 0).UTC()
		}
		if !matcher.Matches(candidate) {
			continue
		}
		rows, err := params.Database.Queries.AutoAddPhotoToAlbum(params.Ctx, db.AutoAddPhotoToAlbumParams{
			AlbumID: album.ID, DeviceSerial: photo.Serial, RelPath: relPath,
		})
		if err != nil {
			return added, fmt.Errorf("add %s: %w", relPath, err)
		}
		added += int(rows)
	}
	return added, nil
}
