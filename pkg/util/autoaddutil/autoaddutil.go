// cspell:ignore phototagutil

// Package autoaddutil is albums that fill themselves (#3568). The account that
// owns an ordinary album can give it an auto-add rule: a range of capture days,
// a set of folders or devices, a set of the owner's own photo tags (#4568), or
// any mix of them. Photos that match are put in the album as items, the same
// pointers a hand-picked photo gets, so no file is copied or moved. The rule
// reads only where a file is, when it was taken, and the tags its owner typed
// on it, never what the picture shows; another account's tags never match.
//
// A photo is added only when the owner can open it and has not archived it or
// made it private; listing the album still checks the reader's own access. An
// added item is marked, and the marked items are the log the owner reads. A
// photo taken out of the album is an exclusion, so the rule does not put it
// back. The rule can be paused, which keeps it and stops it adding, or
// removed, which keeps every photo it added.
//
// Fill runs the rules, for one album or all of them, and Watch runs Fill
// whenever files arrive or move, or the owner's tags change.
package autoaddutil

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

var (
	// ErrInvalidRule reports a rule Validate refuses.
	ErrInvalidRule error = serverutil.NewHttpError(http.StatusBadRequest, "invalid auto-add rule")
	// ErrNotAlbum reports an album that cannot carry a rule: a collection, a
	// system album, or one that is not the caller's.
	ErrNotAlbum error = serverutil.NewHttpError(http.StatusNotFound, "album cannot fill itself")
)

// Rule chooses the photos an album fills itself with. A photo has to match
// every part that is set, and at least one part is.
type Rule struct {
	// From and To are the first and last capture day, in
	// collectionutil.DateLayout, each optional. A photo whose capture date is
	// not known goes by the day it arrived.
	From string `json:"from,omitempty"`
	To   string `json:"to,omitempty"`
	// Folders keeps what is in one of these folders, or beneath it. A folder
	// with an empty path is the whole device.
	Folders []photoutil.FolderRule `json:"folders,omitempty"`
	// Tags keeps what the album's owner tagged with any one of these tag
	// names, matched ignoring case. Only the owner's own tags count; a name
	// the owner has no tag for matches nothing.
	Tags []string `json:"tags,omitempty"`
}

// Normalize trims the days and the tag names and cleans the folders, dropping
// repeats; two tag names that differ only in case are one.
func (r *Rule) Normalize() {
	rules := r.collectionRules()
	rules.Normalize()
	tags := normalizeTags(r.Tags)
	*r = ruleFrom(rules)
	r.Tags = tags
}

// Validate refuses a rule with nothing in it, a day it cannot read, a range
// that ends before it starts, folders photoutil.FolderFilter refuses, a tag
// name phototagutil would refuse, or more than collectionutil.MaxRuleValues
// tags, wrapping ErrInvalidRule. It expects Normalize to have run.
func (r Rule) Validate() error {
	if !r.matchesByPlace() && len(r.Tags) == 0 {
		return fmt.Errorf("%w: a rule needs a date, a folder or a tag", ErrInvalidRule)
	}
	if len(r.Tags) > collectionutil.MaxRuleValues {
		return fmt.Errorf("%w: more than %d tags", ErrInvalidRule, collectionutil.MaxRuleValues)
	}
	for _, tag := range r.Tags {
		if _, _, err := phototagutil.NormalizeName(tag); err != nil {
			return fmt.Errorf("%w: %w", ErrInvalidRule, err)
		}
	}
	if !r.matchesByPlace() {
		return nil
	}
	if err := r.collectionRules().Validate(); err != nil {
		return fmt.Errorf("%w: %s", ErrInvalidRule,
			strings.TrimPrefix(err.Error(), collectionutil.ErrInvalidRules.Error()+": "))
	}
	return nil
}

// Decode reads an album's auto_add column: nil for an album without a rule,
// and an error for one it cannot read.
func Decode(raw sql.NullString) (*Rule, error) {
	if !raw.Valid {
		return nil, nil
	}
	var rule Rule
	if err := json.Unmarshal([]byte(raw.String), &rule); err != nil {
		return nil, fmt.Errorf("read auto-add rule: %w", err)
	}
	return &rule, nil
}

// SetParams sets, pauses or removes one album's rule.
type SetParams struct {
	Ctx     context.Context
	Queries db.Querier
	// UserID owns the album.
	UserID  int64
	AlbumID int64
	// Rule is the album's new rule; nil removes it, and keeps every photo it
	// added.
	Rule *Rule
	// Paused keeps the rule and stops it adding.
	Paused bool
}

// SetResult is the album with its new rule.
type SetResult struct {
	Album db.PhotoAlbum
}

// Set replaces an album's rule. ErrNotAlbum for a collection, a system album,
// or an album that is not the caller's; Validate's error for a rule it
// refuses. Set adds nothing: Fill does.
func Set(params SetParams) (SetResult, error) {
	encoded := sql.NullString{}
	paused := false
	if params.Rule != nil {
		rule := *params.Rule
		rule.Normalize()
		if err := rule.Validate(); err != nil {
			return SetResult{}, err
		}
		raw, err := json.Marshal(rule)
		if err != nil {
			return SetResult{}, err
		}
		encoded, paused = sql.NullString{String: string(raw), Valid: true}, params.Paused
	}
	album, err := params.Queries.SetAlbumAutoAdd(params.Ctx, db.SetAlbumAutoAddParams{
		AutoAdd: encoded, AutoAddPaused: paused, ID: params.AlbumID, UserID: params.UserID,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return SetResult{}, ErrNotAlbum
	}
	if err != nil {
		return SetResult{}, err
	}
	if params.Rule == nil {
		if err := params.Queries.DeleteAlbumExclusions(params.Ctx, album.ID); err != nil {
			return SetResult{}, err
		}
	}
	return SetResult{Album: album}, nil
}

// FillParams runs the albums' rules.
type FillParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// Storage and Registry find and list the devices.
	Storage  *storageutil.StorageService
	Registry vfs.Registry
	// Index answers from memory when one is built; nil walks the VFS.
	Index *indexutil.FileIndex
	// AlbumID runs one album's rule; 0 runs every rule that is on.
	AlbumID int64
}

// FillResult counts the photos added, across every album run.
type FillResult struct {
	Added int
}

// Fill adds to each album the photos its rule matches that it does not hold,
// that its owner can open and keeps in their library, and that the owner has
// not taken out of it. A paused rule, and an album whose owner is no longer
// active, add nothing. One album failing is logged and the rest still run;
// the first error is returned.
func Fill(params FillParams) (FillResult, error) {
	if params.Database == nil {
		return FillResult{}, nil
	}
	albums, err := params.Database.Queries.ListAutoAddAlbums(params.Ctx)
	if err != nil {
		return FillResult{}, fmt.Errorf("list auto-add albums: %w", err)
	}
	var result FillResult
	var firstErr error
	for _, album := range albums {
		if params.AlbumID != 0 && album.ID != params.AlbumID {
			continue
		}
		added, err := fillAlbum(params, album)
		result.Added += added
		if err != nil {
			log.Printf("[auto-add] album %d: %v", album.ID, err)
			if firstErr == nil {
				firstErr = err
			}
		}
	}
	return result, firstErr
}

// WatchParams runs Fill as files arrive.
type WatchParams struct {
	Bus  *eventbus.Bus
	Fill FillParams
	// Delay gathers a burst of events, a phone backing up hundreds of
	// photos, into one run. Zero is DefaultDelay.
	Delay time.Duration
}

// DefaultDelay is how long Watch waits after a file event before it fills
// the albums, so a burst of uploads is one run.
const DefaultDelay = 10 * time.Second

// Watch fills every album once, and again a Delay after each burst of
// uploads, new folders, moves, resyncs, and device changes, until Fill's
// context ends. It blocks; run it on its own goroutine.
func Watch(params WatchParams) {
	if params.Bus == nil && params.Fill.Storage == nil {
		return
	}
	delay := params.Delay
	if delay <= 0 {
		delay = DefaultDelay
	}
	maxWait := 6 * delay
	var events <-chan eventbus.Event
	if params.Bus != nil {
		var unsubscribe func()
		events, unsubscribe = params.Bus.Subscribe("album-auto-add")
		defer unsubscribe()
	}
	devicesChanged := make(chan struct{}, 1)
	if params.Fill.Storage != nil {
		params.Fill.Storage.OnDevicesChanged(func() {
			select {
			case devicesChanged <- struct{}{}:
			default:
			}
		})
	}
	timer := time.NewTimer(delay)
	defer timer.Stop()
	pending := true
	firstPending := time.Now()
	dirty := false
	schedule := func() {
		now := time.Now()
		if !pending {
			pending = true
			firstPending = now
		}
		wait := delay
		remaining := maxWait - now.Sub(firstPending)
		if remaining <= 0 {
			dirty = true
			return
		}
		if remaining < wait {
			wait = remaining
			dirty = true
		}
		if !timer.Stop() {
			select {
			case <-timer.C:
			default:
			}
		}
		timer.Reset(wait)
	}
	for {
		select {
		case <-params.Fill.Ctx.Done():
			return
		case evt, ok := <-events:
			if !ok {
				return
			}
			if !fills(evt.Kind) {
				continue
			}
			schedule()
		case <-devicesChanged:
			schedule()
		case <-timer.C:
			pending = false
			retrigger := dirty
			dirty = false
			fill := params.Fill
			fill.AlbumID = 0
			if _, err := Fill(fill); err != nil {
				log.Printf("[auto-add] fill: %v", err)
			}
			if params.Fill.Ctx.Err() != nil {
				return
			}
			if retrigger {
				schedule()
			}
		}
	}
}
