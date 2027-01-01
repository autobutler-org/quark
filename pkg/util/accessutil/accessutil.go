// Package accessutil answers who may reach a path (#1902).
//
// Access is recorded in the path_access table, keyed by (device serial,
// canonical path), and is additive down the tree: a path's level is the
// highest level granted on it or on any ancestor. Admins bypass the table, so a
// path nobody was granted is admin-only.
//
// Callers load a principal's rows once per request with [Load] and ask the
// returned [Access] as many questions as they need; nothing after the load
// touches the database.
package accessutil

import (
	"container/list"
	"context"
	"database/sql"
	"errors"
	"log/slog"
	"net/http"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// Level is how much a principal may do with a path. Levels are ordered, so a
// higher one includes everything a lower one allows.
type Level int

const (
	// None allows nothing.
	None Level = iota
	// Read allows listing, stat and download.
	Read
	// Write allows creating, changing, moving and deleting.
	Write
	// Owner is write plus, in later phases, sharing.
	Owner
)

// String is the spelling the path_access table stores. None has no row, so it
// has no spelling.
func (l Level) String() string {
	switch l {
	case Read:
		return "read"
	case Write:
		return "write"
	case Owner:
		return "owner"
	default:
		return ""
	}
}

// Principal is who a request acts as. The zero value is nobody and is denied
// everything, so a request that never set one fails closed.
type Principal struct {
	UserID  int64
	IsAdmin bool
}

// System is the principal background work and admin-only code paths act as.
// It is allowed everything without a database.
var System = Principal{IsAdmin: true}

// ErrNoDatabase reports a write to the access table with no database to write
// it to.
var ErrNoDatabase = errors.New("accessutil: no database")

// ErrMoveIntoItself reports a move of rows onto a path inside the one moved,
// or out of a path onto one of its ancestors. No filesystem move can do either.
var ErrMoveIntoItself = errors.New("accessutil: cannot move a path into itself")

// Canonical spells a path the one way the access table keys it:
// slash-separated, cleaned, no leading slash, and "" for the device root. So
// "Photos", "/Photos" and "Photos/" are the same row, and ".." cannot climb
// out of the root.
func Canonical(p string) string {
	return strings.TrimPrefix(path.Clean("/"+filepath.ToSlash(p)), "/")
}

// IsHomeRoot reports whether a path is an account's home itself,
// users/<username> on the internal device, rather than something inside it.
// The home carries the account's owner grant, so moving or trashing it would
// strand the account and let RepairHomes create an empty one in its place
// (#2016). A users/<name> folder on any other device is an ordinary folder.
func IsHomeRoot(serial, p string) bool {
	if serial != "" {
		return false
	}
	dir, name := path.Split(Canonical(p))
	return dir == authutil.UsersDirName+"/" && name != ""
}

// HomeCheck returns a test of whether a file is inside the home of the account
// named username on the internal drive, both as its path spells it and once
// its symlinks are followed: a link to a shared folder is not in the home it
// was made in. With no username nothing is.
func HomeCheck(storage *storageutil.StorageService, username string) (func(serial, p string) bool, error) {
	if username == "" || storage == nil {
		return func(string, string) bool { return false }, nil
	}
	devices, err := storage.GetManagedRoots()
	if err != nil {
		return nil, err
	}
	filesDir, attached := filesDirsBySerial(devices)[""]
	home := authutil.HomeRelPath(username)
	return func(serial, p string) bool {
		rel := Canonical(p)
		if serial != "" || !attached || !isBeneath(home, rel) {
			return false
		}
		resolved, ok := resolveRel(filesDir, rel)
		return ok && isBeneath(home, resolved)
	}, nil
}

// IsGroupRoot reports whether a path is a group's folder itself,
// groups/<name> on the internal device, rather than something inside it. The
// folder carries the group's grant, so a member moving or trashing it would
// take the whole group's space with it (#2016). A groups/<name> folder on any
// other device is an ordinary folder.
func IsGroupRoot(serial, p string) bool {
	if serial != "" {
		return false
	}
	dir, name := path.Split(Canonical(p))
	return dir == authutil.GroupsDirName+"/" && name != ""
}

// Access is one principal's rows, resolved in memory.
type Access struct {
	principal Principal
	// levels maps a device serial to the level granted exactly at each
	// canonical path on it.
	levels map[string]map[string]Level
	// albumReads maps a device serial to canonical photo paths the principal
	// may view solely because they belong to a shared photo album (#1952).
	// Kept separate from levels so shared-album photos never leak into Files
	// folder listings, Shared with me in Files, or write permissions.
	albumReads map[string]map[string]struct{}
	// filesDirs maps the serial of every attached device to its files
	// directory. A serial missing here is a device that is not attached.
	filesDirs map[string]string
}

// LoadParams loads what a principal has been granted.
type LoadParams struct {
	Ctx context.Context
	// Database holds the rows. Nil denies every non-admin everything.
	Database *db.DatabaseSqlc
	// Storage lists the attached devices a path may be on. Nil denies every
	// non-admin everything.
	Storage   *storageutil.StorageService
	Principal Principal
}

// LoadResult is the loaded access.
type LoadResult struct {
	Access Access
}

// Load reads the principal's rows. An admin needs none and gets no query.
func Load(params LoadParams) (LoadResult, error) {
	access := Access{principal: params.Principal}
	if params.Principal.IsAdmin || params.Principal.UserID == 0 ||
		params.Database == nil || params.Storage == nil {
		return LoadResult{Access: access}, nil
	}

	// ponytail: loads every row that applies to the user and resolves
	// ancestors in memory. Upgrade to a query on the ancestors of the requested
	// path if a household grows enough rows for this to show up.
	rows, err := params.Database.Queries.ListPathAccessForUser(params.Ctx,
		sql.NullInt64{Int64: params.Principal.UserID, Valid: true})
	if err != nil {
		return LoadResult{}, err
	}
	albumRows, err := params.Database.Queries.ListSharedAlbumPhotoPathsForUser(params.Ctx, params.Principal.UserID)
	if err != nil {
		return LoadResult{}, err
	}
	devices, err := params.Storage.GetManagedRoots()
	if err != nil {
		return LoadResult{}, err
	}

	access.levels = levelsFromRows(rows)
	access.albumReads = albumReadsFromRows(albumRows)
	access.filesDirs = filesDirsBySerial(devices)
	return LoadResult{Access: access}, nil
}

// FolderReader is the access of a caller who may read one folder and nothing
// else, as a visitor to a published folder may (#1754).
func FolderReader(storage *storageutil.StorageService, serial, p string) (Access, error) {
	devices, err := storage.GetManagedRoots()
	if err != nil {
		return Access{}, err
	}
	return Access{
		levels:    map[string]map[string]Level{serial: {Canonical(p): Read}},
		filesDirs: filesDirsBySerial(devices),
	}, nil
}

// LoadRequest loads the access of whoever a request acts as, once per request.
// requireAuth puts the principal on the context; a request that arrives without
// one gets the zero principal, which is denied everything.
func LoadRequest(c *gin.Context, database *db.DatabaseSqlc, storage *storageutil.StorageService) (Access, error) {
	principal, _ := ctxutil.Get[Principal](c, "principal")
	result, err := Load(LoadParams{
		Ctx:       c.Request.Context(),
		Database:  database,
		Storage:   storage,
		Principal: principal,
	})
	return result.Access, err
}

// Principal is who the access was loaded for.
func (a Access) Principal() Principal {
	return a.principal
}

// PathRoot identifies one readable device/path prefix granted to a principal.
// An empty Prefix means the entire device Serial is readable.
type PathRoot struct {
	Serial string
	Prefix string
}

// ReadableRoots returns the minimal set of attached (Serial, Prefix) roots the
// principal holds at least Read access on, for SQL prefix pushdown (#3001).
// For an admin it returns (nil, true) meaning unrestricted access across all
// devices. Callers still check [Access.Check] on returned rows so symlink
// confinement remains authoritative.
func (a Access) ReadableRoots() (roots []PathRoot, unrestricted bool) {
	if a.principal.IsAdmin {
		return nil, true
	}
	serials := make([]string, 0, len(a.levels))
	for serial := range a.levels {
		if _, attached := a.filesDirs[serial]; !attached {
			continue
		}
		serials = append(serials, serial)
	}
	slices.Sort(serials)
	for _, serial := range serials {
		granted := a.levels[serial]
		if granted[""] >= Read {
			roots = append(roots, PathRoot{Serial: serial, Prefix: ""})
			continue
		}
		paths := make([]string, 0, len(granted))
		for p, lvl := range granted {
			if lvl >= Read {
				paths = append(paths, Canonical(p))
			}
		}
		slices.Sort(paths)
		kept := paths[:0]
		for _, p := range paths {
			covered := false
			for _, ancestor := range kept {
				if p == ancestor || (ancestor != "" && strings.HasPrefix(p, ancestor+"/")) {
					covered = true
					break
				}
			}
			if !covered {
				kept = append(kept, p)
			}
		}
		for _, p := range kept {
			roots = append(roots, PathRoot{Serial: serial, Prefix: p})
		}
	}
	return roots, false
}

// Level is the highest level granted on the path or any ancestor, read from
// the rows alone. It does not resolve symlinks or check that the device is
// attached; [Access.Check] does.
func (a Access) Level(serial, p string) Level {
	if a.principal.IsAdmin {
		return Owner
	}
	paths := a.levels[serial]
	if len(paths) == 0 {
		return None
	}
	rel := Canonical(p)
	level := paths[""]
	for i := range len(rel) {
		if rel[i] == '/' {
			level = max(level, paths[rel[:i]])
		}
	}
	if rel != "" {
		level = max(level, paths[rel])
	}
	return level
}

// HasBeneath reports whether anything strictly inside the path was granted.
// It is what lets /Family show up on the way to a folder shared at
// /Family/Bob.
func (a Access) HasBeneath(serial, p string) bool {
	if a.principal.IsAdmin {
		return true
	}
	rel := Canonical(p)
	// ponytail: linear in the user's rows on the device; index by prefix if
	// row counts grow large.
	for granted := range a.levels[serial] {
		if isBeneath(rel, granted) {
			return true
		}
	}
	return false
}

// CheckResult is what a principal may do with one path.
type CheckResult struct {
	// Level is the effective level after symlink resolution.
	Level Level
	// Readable reports whether the caller may know the path exists. A handler
	// answers 404 when it is false.
	Readable bool
	// Allowed reports whether the level reaches the one asked for. A handler
	// answers 403 when the path is readable but this is false.
	Allowed bool
}

// Check reports what the principal may do with a path, for the level a
// handler requires.
//
// For a non-admin, a serial that names no attached device is unreadable, and
// so is a path whose symlinks lead out of the device's files directory. A path
// that resolves somewhere else inside it takes the lower of the two levels, so
// a link inside a shared folder cannot reach what the link points at unless
// that was shared too.
func (a Access) Check(serial, p string, required Level) CheckResult {
	if a.principal.IsAdmin {
		return CheckResult{Level: Owner, Readable: true, Allowed: true}
	}
	filesDir, attached := a.filesDirs[serial]
	if !attached {
		return CheckResult{}
	}
	rel := Canonical(p)
	level := a.Level(serial, rel)
	if level == None {
		return CheckResult{}
	}
	resolved, ok := resolveRel(filesDir, rel)
	if !ok {
		return CheckResult{}
	}
	if resolved != rel {
		level = min(level, a.Level(serial, resolved))
	}
	return CheckResult{Level: level, Readable: level >= Read, Allowed: level >= required}
}

// CanReadSharedAlbumPhoto reports whether the principal has view-only access to
// the exact photo path at (serial, p) through membership in a shared photo
// album (#1952). It enforces device attachment and symlink confinement, and
// never grants access to enclosing folders or write permissions.
func (a Access) CanReadSharedAlbumPhoto(serial, p string) bool {
	if a.principal.IsAdmin {
		return true
	}
	filesDir, attached := a.filesDirs[serial]
	if !attached {
		return false
	}
	rel := Canonical(p)
	if rel == "" {
		return false
	}
	if _, ok := a.albumReads[serial][rel]; !ok {
		return false
	}
	resolved, ok := resolveRel(filesDir, rel)
	if !ok {
		return false
	}
	if resolved != rel {
		if a.Level(serial, resolved) >= Read {
			return true
		}
		_, ok = a.albumReads[serial][resolved]
		return ok
	}
	return true
}

// CanReadPhoto reports whether the principal may view the photo at (serial, p),
// either via path access or via membership in a shared photo album (#1952).
func (a Access) CanReadPhoto(serial, p string) bool {
	return a.Check(serial, p, Read).Readable || a.CanReadSharedAlbumPhoto(serial, p)
}

// VisibleOnAny reports whether a folder listing merged across devices may be
// shown at all: the folder is visible on one of the serials, or on any
// attached device when serials is empty.
func (a Access) VisibleOnAny(serials []string, p string) bool {
	if a.principal.IsAdmin {
		return true
	}
	candidates := make([]string, 0, len(a.filesDirs))
	if len(serials) > 0 {
		candidates = append(candidates, serials...)
	} else {
		for serial := range a.filesDirs {
			candidates = append(candidates, serial)
		}
	}
	for _, serial := range candidates {
		if a.Visible(serial, p) {
			return true
		}
	}
	return false
}

// Visible reports whether a listing may show the path: the principal can read
// it, or something beneath it was shared with them.
func (a Access) Visible(serial, p string) bool {
	if a.principal.IsAdmin {
		return true
	}
	if _, attached := a.filesDirs[serial]; !attached {
		return false
	}
	return a.Check(serial, p, Read).Readable || a.HasBeneath(serial, p)
}

// VisibleChildrenParams filters a directory listing.
type VisibleChildrenParams[T any] struct {
	Access   Access
	Children []T
	// Locate names the device and path of a child.
	Locate func(child T) (serial, path string)
}

// VisibleChildrenResult is the listing the principal may see.
type VisibleChildrenResult[T any] struct {
	Children []T
}

// VisibleChildren keeps the children a listing may show. An admin's listing
// comes back as it went in.
func VisibleChildren[T any](params VisibleChildrenParams[T]) VisibleChildrenResult[T] {
	if params.Access.principal.IsAdmin {
		return VisibleChildrenResult[T]{Children: params.Children}
	}
	kept := make([]T, 0, len(params.Children))
	for _, child := range params.Children {
		if params.Access.Visible(params.Locate(child)) {
			kept = append(kept, child)
		}
	}
	return VisibleChildrenResult[T]{Children: kept}
}

// GrantOwnerIfNeededParams gives the caller ownership of something they just
// created.
type GrantOwnerIfNeededParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// Access is the caller's access as loaded for the request.
	Access       Access
	DeviceSerial string
	Path         string
}

// GrantOwnerIfNeededResult reports whether a row was written.
type GrantOwnerIfNeededResult struct {
	Granted bool
}

// GrantOwnerIfNeeded records the caller as owner of a path they created. An
// admin needs no row, and neither does a caller who already owns the path
// through an ancestor, so uploading into your own folder adds nothing.
func GrantOwnerIfNeeded(params GrantOwnerIfNeededParams) (GrantOwnerIfNeededResult, error) {
	principal := params.Access.principal
	if principal.IsAdmin || params.Access.Level(params.DeviceSerial, params.Path) >= Owner {
		return GrantOwnerIfNeededResult{}, nil
	}
	if params.Database == nil || principal.UserID == 0 {
		return GrantOwnerIfNeededResult{}, ErrNoDatabase
	}
	if err := params.Database.Queries.SetUserPathAccess(params.Ctx, db.SetUserPathAccessParams{
		DeviceSerial: params.DeviceSerial,
		RelPath:      Canonical(params.Path),
		UserID:       sql.NullInt64{Int64: principal.UserID, Valid: true},
		Level:        Owner.String(),
	}); err != nil {
		return GrantOwnerIfNeededResult{}, err
	}
	return GrantOwnerIfNeededResult{Granted: true}, nil
}

func RecordOwner(ctx context.Context, database *db.DatabaseSqlc, access Access, serial, path string) {
	if _, err := GrantOwnerIfNeeded(GrantOwnerIfNeededParams{
		Ctx: ctx, Database: database, Access: access, DeviceSerial: serial, Path: path,
	}); err != nil {
		slog.Error("access: could not record the owner of a new item", "path", path, "serial", serial, "err", err)
	}
}

// MoveRowsParams carries access rows along with something that moved.
type MoveRowsParams struct {
	Ctx context.Context
	// Database holds the rows. Nil does nothing.
	Database *db.DatabaseSqlc
	// EventBus hears access_changed when any row moved. Nil skips it.
	EventBus  *eventbus.Bus
	OldSerial string
	OldPath   string
	NewSerial string
	NewPath   string
}

// MoveRowsResult counts the rows that moved.
type MoveRowsResult struct {
	Moved int64
}

// MoveRows points the rows on a path and everything beneath it at where it
// went, including onto another device (#1905). Rows on the destination and
// beneath it are dropped first: whatever they described has been replaced.
// Both happen in one transaction.
//
// Every account's archive and private marks (photo_visibility, #3499) move in
// the same transaction, because they too describe the file at a path. Moving
// into and out of the trash comes through here, so a private photo stays
// private while it sits in the trash and after it is restored. Published
// folders (#1754) move with them.
func MoveRows(params MoveRowsParams) (MoveRowsResult, error) {
	oldPath, newPath := Canonical(params.OldPath), Canonical(params.NewPath)
	sameDevice := params.OldSerial == params.NewSerial
	if params.Database == nil || oldPath == "" || newPath == "" || (sameDevice && oldPath == newPath) {
		return MoveRowsResult{}, nil
	}
	if sameDevice && (isBeneath(oldPath, newPath) || isBeneath(newPath, oldPath)) {
		return MoveRowsResult{}, ErrMoveIntoItself
	}

	var moved int64
	err := db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		if _, err := q.DeletePathAccessTree(params.Ctx, db.DeletePathAccessTreeParams{
			DeviceSerial: params.NewSerial,
			RelPath:      newPath,
		}); err != nil {
			return err
		}
		n, err := q.MovePathAccessTree(params.Ctx, db.MovePathAccessTreeParams{
			NewDeviceSerial: params.NewSerial,
			NewRelPath:      newPath,
			OldDeviceSerial: params.OldSerial,
			OldRelPath:      oldPath,
		})
		if err != nil {
			return err
		}
		moved = n
		if err := moveSites(params.Ctx, q, params.OldSerial, oldPath, params.NewSerial, newPath); err != nil {
			return err
		}
		if err := moveShareLinks(params.Ctx, q, params.OldSerial, oldPath, params.NewSerial, newPath); err != nil {
			return err
		}
		return moveMarks(params.Ctx, q, params.OldSerial, oldPath, params.NewSerial, newPath)
	})
	if err != nil {
		return MoveRowsResult{}, err
	}
	if moved > 0 && params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventAccessChanged,
			Path:         newPath,
			DeviceSerial: params.NewSerial,
		})
	}
	return MoveRowsResult{Moved: moved}, nil
}

// DeleteRowsParams drops the access rows of paths that are gone for good.
type DeleteRowsParams struct {
	Ctx context.Context
	// Database holds the rows. Nil does nothing.
	Database *db.DatabaseSqlc
	// EventBus hears access_changed for each path that lost rows. Nil skips it.
	EventBus     *eventbus.Bus
	DeviceSerial string
	// Paths are the deleted paths; each takes everything beneath it.
	Paths []string
}

// DeleteRowsResult counts the rows deleted.
type DeleteRowsResult struct {
	Deleted int64
}

// DeleteRows drops the rows on each path and everything beneath it, in one
// transaction, so something created at that path later starts with none
// (#1905). A device root is never deleted, so its rows are never dropped.
// Every account's archive and private marks on those paths go with them
// (#3499), and so does what was published there (#1754).
func DeleteRows(params DeleteRowsParams) (DeleteRowsResult, error) {
	if params.Database == nil || len(params.Paths) == 0 {
		return DeleteRowsResult{}, nil
	}

	var deleted int64
	changed := make([]string, 0, len(params.Paths))
	shareChanged := make([]string, 0)
	err := db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		for _, p := range params.Paths {
			rel := Canonical(p)
			if rel == "" {
				continue
			}
			n, err := q.DeletePathAccessTree(params.Ctx, db.DeletePathAccessTreeParams{
				DeviceSerial: params.DeviceSerial,
				RelPath:      rel,
			})
			if err != nil {
				return err
			}
			if err := q.DeletePhotoVisibilityUnder(params.Ctx, db.DeletePhotoVisibilityUnderParams{
				DeviceSerial: params.DeviceSerial,
				RelPath:      rel,
			}); err != nil {
				return err
			}
			if err := q.DeletePublishedFoldersUnder(params.Ctx, db.DeletePublishedFoldersUnderParams{
				DeviceSerial: params.DeviceSerial,
				RelPath:      rel,
			}); err != nil {
				return err
			}
			shareDeleted, err := q.DeleteShareLinksUnder(params.Ctx, db.DeleteShareLinksUnderParams{
				DeviceSerial: params.DeviceSerial,
				RelPath:      rel,
			})
			if err != nil {
				return err
			}
			if shareDeleted > 0 {
				shareChanged = append(shareChanged, rel)
			}
			if n > 0 {
				deleted += n
				changed = append(changed, rel)
			}
		}
		return nil
	})
	if err != nil {
		return DeleteRowsResult{}, err
	}
	if params.EventBus != nil {
		for _, rel := range changed {
			params.EventBus.Publish(eventbus.Event{
				Kind:         eventbus.EventAccessChanged,
				Path:         rel,
				DeviceSerial: params.DeviceSerial,
			})
		}
		for _, rel := range shareChanged {
			params.EventBus.Publish(eventbus.Event{
				Kind:         eventbus.EventShareLinksChanged,
				DeviceSerial: params.DeviceSerial,
				Data: eventbus.ShareLinksChanged{
					DeviceSerial: params.DeviceSerial,
					RelPath:      rel,
				},
			})
		}
	}
	return DeleteRowsResult{Deleted: deleted}, nil
}

// FilterEventParams decides what one event stream subscriber hears (#1906).
type FilterEventParams struct {
	// Access is the subscriber's access as it stands for this event.
	Access Access
	// Previous is their access from before the access_changed event being
	// filtered reloaded it. It is only read for access_changed.
	Previous Access
	Event    eventbus.Event
}

// FilterEventResult is what to send the subscriber, if anything.
type FilterEventResult struct {
	Event   eventbus.Event
	Deliver bool
}

// FilterEvent decides whether a subscriber hears an event, and in what form.
// It reads only the snapshots it is given, never the database.
//
//   - chat_message_created, chat_message_deleted, chat_reaction_changed,
//     chat_branch_changed, chat_pins_changed, chat_resources_changed,
//     chat_system_notice and chat_poll_closed pass only to their audience, the
//     channel's readers: holders of read_messages, never a delegated manager.
//     chat_poll_answer_changed and chat_poll_answers_changed pass only to the
//     readers who may see that answer under the poll's settings. Admins get
//     no pass: a message is for the people in the conversation.
//   - chat_key_needed and chat_key_granted pass only to their audience, the
//     members who can fill a grant or just got one: an admin who isn't in
//     the channel holds no key to act on. chat_channel_changed for a direct
//     message (#2423) passes only to its members too, admins included.
//   - chat_presence_changed passes only to its audience, the accounts that
//     share a channel or direct message with the account that came or went.
//     An admin outside it gets nothing.
//   - chat_read_marker_changed passes only to the account whose marker moved,
//     so its other sessions clear their unread count. Admins get no pass here
//     either.
//   - chat_saved_changed passes only to the account whose saved chat
//     messages changed (#3562). The list is private, admins too.
//   - vault_changed passes only to the account whose vault changed, so its
//     other sessions refetch. The vault is private to its owner, admins too.
//   - feed_changed passes only to the account whose subscription changed,
//     or to the accounts in its audience for a feed published to groups
//     (#5175). A feed URL can carry a private token, and the event never
//     carries it. Admins get no pass here either.
//   - feed_state_changed passes only to the account whose entry states changed
//     (#3719), so its other devices stay in sync. Admins get no pass either.
//   - photo_tags_changed passes only to the account whose tags changed (#4550).
//     Admins have their own tags and get no pass here either.
//   - music_command passes only to the account whose player it is for
//     (#4730). Admins get no pass here either: a frame controls one person's
//     music.
//   - photos_changed passes with only the photos the account can
//     read, and not at all when it can read none (#4175).
//   - Otherwise an admin hears every event unchanged.
//   - trash_changed, account_changed, music_library_changed,
//     book_library_changed, chat_emoji_changed, chat_nicknames_changed and
//     chat_areas_changed carry no path and pass: each tells an open app to
//     refetch something that answers for the caller already. The backup events are appliance-wide and are
//     dropped.
//   - A move between two readable paths passes. A move into a readable path
//     from an unreadable one reads as an upload into the new path's folder, and
//     one out of a readable path into an unreadable one as a delete of the old
//     path. A move between two unreadable paths is dropped.
//   - access_changed passes when its path is visible to the subscriber before
//     or after the change, so a listing that just gained or lost entries
//     reloads. One with no path, from a group membership change or a deleted
//     group (#1910), may have changed anything and always passes.
//   - A job_* event carries no path and passes when CanSeeJob shows its job,
//     with the job's error left out (#1979).
//   - chat_channel_changed carries no path and passes when the subscriber is
//     in its audience: an account with a non-empty set on the channel before
//     or after the change, which chatutil works out with ResolvePerms. Admins,
//     who may manage any named channel, hear it through the admin rule.
//   - Anything else passes when its path is readable.
func FilterEvent(params FilterEventParams) FilterEventResult {
	evt := params.Event
	access := params.Access
	// Chat messages are for the channel's members alone; being an admin
	// doesn't add anyone to a channel (#2418), so this goes before the admin
	// pass below.
	if evt.Kind == eventbus.EventChatMessageCreated || evt.Kind == eventbus.EventChatMessageDeleted ||
		evt.Kind == eventbus.EventChatMessageEdited || evt.Kind == eventbus.EventChatPollClosed {
		changed, ok := evt.Data.(eventbus.ChatMessageChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatReactionChanged {
		changed, ok := evt.Data.(eventbus.ChatReactionChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatBranchChanged {
		changed, ok := evt.Data.(eventbus.ChatBranchChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatPinsChanged {
		changed, ok := evt.Data.(eventbus.ChatPinsChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatResourcesChanged {
		changed, ok := evt.Data.(eventbus.ChatResourcesChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatSystemNotice {
		changed, ok := evt.Data.(eventbus.ChatSystemNoticeChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatPollAnswerChanged {
		changed, ok := evt.Data.(eventbus.ChatPollAnswerChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatPollAnswersChanged {
		changed, ok := evt.Data.(eventbus.ChatPollAnswersChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatTyping {
		changed, ok := evt.Data.(eventbus.ChatTyping)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatPresenceChanged {
		changed, ok := evt.Data.(eventbus.ChatPresenceChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatRoomChanged {
		changed, ok := evt.Data.(eventbus.ChatRoomChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if changed, ok := evt.Data.(eventbus.ChatChannelChanged); ok &&
		(changed.Direct || evt.Kind == eventbus.EventChatKeyNeeded || evt.Kind == eventbus.EventChatKeyGranted) {
		return FilterEventResult{Event: evt, Deliver: slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventChatReadMarkerChanged {
		changed, ok := evt.Data.(eventbus.ChatReadMarkerChanged)
		return FilterEventResult{Event: evt, Deliver: ok && changed.UserID != 0 && changed.UserID == access.principal.UserID}
	}
	if evt.Kind == eventbus.EventChatSavedChanged {
		changed, ok := evt.Data.(eventbus.ChatSavedChanged)
		return FilterEventResult{Event: evt, Deliver: ok && changed.UserID != 0 && changed.UserID == access.principal.UserID}
	}
	if evt.Kind == eventbus.EventVaultChanged {
		changed, ok := evt.Data.(eventbus.VaultChanged)
		return FilterEventResult{Event: evt, Deliver: ok && changed.UserID != 0 && changed.UserID == access.principal.UserID}
	}
	if evt.Kind == eventbus.EventFeedChanged {
		changed, ok := evt.Data.(eventbus.FeedChanged)
		return FilterEventResult{Event: evt, Deliver: ok && feedReaches(changed.UserID, changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventFeedStateChanged {
		changed, ok := evt.Data.(eventbus.FeedStateChanged)
		return FilterEventResult{Event: evt, Deliver: ok && changed.UserID != 0 && changed.UserID == access.principal.UserID}
	}
	if evt.Kind == eventbus.EventFeedSynced {
		synced, ok := evt.Data.(eventbus.FeedSynced)
		if !ok || access.principal.UserID == 0 {
			return FilterEventResult{}
		}
		var mine []eventbus.FeedSyncResult
		var notModified, newEntries, failures int
		for _, f := range synced.Feeds {
			if !feedReaches(f.UserID, f.Audience, access.principal.UserID) {
				continue
			}
			mine = append(mine, f)
			if f.NotModified {
				notModified++
			}
			newEntries += f.NewEntries
			if f.Failed {
				failures++
			}
		}
		if len(mine) == 0 {
			return FilterEventResult{}
		}
		synced.FeedsPolled = len(mine)
		synced.NotModified = notModified
		synced.NewEntries = newEntries
		synced.Failures = failures
		synced.Feeds = mine
		evt.Data = synced
		return FilterEventResult{Event: evt, Deliver: true}
	}
	if evt.Kind == eventbus.EventPhotoTagsChanged {
		changed, ok := evt.Data.(eventbus.PhotoTagsChanged)
		return FilterEventResult{Event: evt, Deliver: ok && changed.UserID != 0 && changed.UserID == access.principal.UserID}
	}
	if evt.Kind == eventbus.EventAlbumsChanged {
		changed, ok := evt.Data.(eventbus.AlbumsChanged)
		return FilterEventResult{Event: evt, Deliver: ok && access.principal.UserID != 0 && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventPhotoCommentsChanged {
		changed, ok := evt.Data.(eventbus.PhotoCommentsChanged)
		return FilterEventResult{Event: evt, Deliver: ok && access.principal.UserID != 0 && slices.Contains(changed.Audience, access.principal.UserID)}
	}
	if evt.Kind == eventbus.EventMusicCommand {
		command, ok := evt.Data.(eventbus.MusicCommand)
		return FilterEventResult{Event: evt, Deliver: ok && command.UserID != 0 && command.UserID == access.principal.UserID}
	}
	if evt.Kind == eventbus.EventUploadSessionChanged {
		changed, ok := evt.Data.(eventbus.UploadSessionChanged)
		return FilterEventResult{Event: evt, Deliver: ok && changed.UserID != 0 && changed.UserID == access.principal.UserID}
	}
	if evt.Kind == eventbus.EventShareLinksChanged {
		changed, ok := evt.Data.(eventbus.ShareLinksChanged)
		if !ok {
			return FilterEventResult{}
		}
		deliver := access.principal.IsAdmin ||
			(changed.UserID != 0 && changed.UserID == access.principal.UserID) ||
			(changed.RelPath != "" && access.Check(changed.DeviceSerial, changed.RelPath, Owner).Allowed)
		return FilterEventResult{Event: evt, Deliver: deliver}
	}
	if evt.Kind == eventbus.EventPhotosChanged {
		changed, ok := evt.Data.(eventbus.PhotosChanged)
		if !ok {
			return FilterEventResult{}
		}
		var visible []eventbus.PhotoRef
		for _, photo := range changed.Photos {
			if access.CanReadPhoto(photo.Serial, photo.RelPath) {
				visible = append(visible, photo)
			}
		}
		evt.Data = eventbus.PhotosChanged{Photos: visible}
		return FilterEventResult{Event: evt, Deliver: len(visible) > 0}
	}
	if access.principal.IsAdmin {
		return FilterEventResult{Event: evt, Deliver: true}
	}
	readable := func(p string) bool {
		return access.Check(evt.DeviceSerial, p, Read).Readable
	}

	switch evt.Kind {
	case eventbus.EventTrashChanged, eventbus.EventAccountChanged, eventbus.EventFeatureFlagChanged,
		eventbus.EventPublicSettingsChanged, eventbus.EventHostnameChanged, eventbus.EventCalendarChanged,
		eventbus.EventMusicLibraryChanged, eventbus.EventBookLibraryChanged, eventbus.EventBackupChecked,
		eventbus.EventDictionaryPacksChanged, eventbus.EventChatEmojiChanged,
		eventbus.EventChatNicknamesChanged, eventbus.EventChatAreasChanged, eventbus.EventResync, eventbus.EventBluetoothChime:
		return FilterEventResult{Event: evt, Deliver: true}
	case eventbus.EventBackupStarted, eventbus.EventBackupProgress, eventbus.EventBackupCompleted,
		eventbus.EventBackupFailed, eventbus.EventBackupDeleted, eventbus.EventBackupScheduleChanged,
		eventbus.EventBackupKeyConfirmed,
		eventbus.EventDevicesChanged, eventbus.EventAutoUpdateSettingsChanged,
		eventbus.EventAutoUpdateStatusChanged, eventbus.EventBluetoothChanged:
		return FilterEventResult{}
	case eventbus.EventMove:
		oldReadable, newReadable := readable(evt.Path), readable(evt.NewPath)
		switch {
		case oldReadable && newReadable:
			return FilterEventResult{Event: evt, Deliver: true}
		case newReadable:
			return FilterEventResult{Deliver: true, Event: eventbus.Event{
				Kind:         eventbus.EventUpload,
				Path:         Canonical(path.Dir(Canonical(evt.NewPath))),
				DeviceSerial: evt.DeviceSerial,
			}}
		case oldReadable:
			return FilterEventResult{Deliver: true, Event: eventbus.Event{
				Kind:         eventbus.EventDelete,
				Path:         evt.Path,
				DeviceSerial: evt.DeviceSerial,
			}}
		default:
			return FilterEventResult{}
		}
	case eventbus.EventAccessChanged:
		visible := Canonical(evt.Path) == "" ||
			params.Previous.Visible(evt.DeviceSerial, evt.Path) || access.Visible(evt.DeviceSerial, evt.Path)
		return FilterEventResult{Event: evt, Deliver: visible}
	case eventbus.EventJobQueued, eventbus.EventJobStarted, eventbus.EventJobProgress,
		eventbus.EventJobCompleted, eventbus.EventJobFailed, eventbus.EventJobCanceled:
		job, ok := evt.Data.(jobutil.Job)
		if !ok || !access.CanSeeJob(job) {
			return FilterEventResult{}
		}
		evt.Data = access.RedactJob(job)
		return FilterEventResult{Event: evt, Deliver: true}
	case eventbus.EventChatChannelChanged:
		changed, ok := evt.Data.(eventbus.ChatChannelChanged)
		return FilterEventResult{Event: evt, Deliver: ok && slices.Contains(changed.Audience, access.principal.UserID)}
	default:
		return FilterEventResult{Event: evt, Deliver: readable(evt.Path)}
	}
}

// CanSeeTrash reports whether a trashed item is shown to the principal: they
// trashed it, they can read where it came from, or they can read where its
// access rows sit while it is in the trash. An item that does not record who
// trashed it predates the per-user trash and is admin-only (#1905).
func (a Access) CanSeeTrash(serial, trashName, originalPath string, trashedBy int64) bool {
	if a.principal.IsAdmin {
		return true
	}
	if trashedBy == 0 {
		return false
	}
	if trashedBy == a.principal.UserID {
		return true
	}
	if originalPath != "" && a.Level(serial, originalPath) >= Read {
		return true
	}
	return a.Level(serial, storageutil.TrashPath(trashName, "")) >= Read
}

// CanDeleteTrash reports whether the principal may delete a trashed item for
// good: they trashed it, they can write the folder it came from, or they are
// an admin (#1905).
func (a Access) CanDeleteTrash(serial, originalPath string, trashedBy int64) bool {
	if a.principal.IsAdmin {
		return true
	}
	if trashedBy != 0 && trashedBy == a.principal.UserID {
		return true
	}
	return originalPath != "" && a.Level(serial, path.Dir(Canonical(originalPath))) >= Write
}

// VisibleTrashParams filters a trash listing.
type VisibleTrashParams struct {
	Access       Access
	DeviceSerial string
	Items        []storageutil.TrashItem
}

// VisibleTrashResult is the trash the principal may see.
type VisibleTrashResult struct {
	Items []storageutil.TrashItem
}

// VisibleTrash keeps the trash items CanSeeTrash shows. It never returns a nil
// slice, so an empty listing serializes as [].
func VisibleTrash(params VisibleTrashParams) VisibleTrashResult {
	kept := make([]storageutil.TrashItem, 0, len(params.Items))
	for _, item := range params.Items {
		if params.Access.CanSeeTrash(params.DeviceSerial, item.TrashName, item.OriginalPath, item.TrashedBy) {
			kept = append(kept, item)
		}
	}
	return VisibleTrashResult{Items: kept}
}

// CanSeeJob reports whether a job is shown to the principal (#1979). An admin
// sees every job. Anyone else sees only a job they queued, and only while they
// can still read the file it works on. A job with no creator is admin-only.
func (a Access) CanSeeJob(job jobutil.Job) bool {
	if a.principal.IsAdmin {
		return true
	}
	if job.UserID == 0 || job.UserID != a.principal.UserID {
		return false
	}
	serial, relPath := job.Source()
	return relPath == "" || a.Check(serial, relPath, Read).Readable
}

// RedactJob is a job as the principal is shown it. Only an admin sees its
// Error, which can hold host paths and tool output.
func (a Access) RedactJob(job jobutil.Job) jobutil.Job {
	if !a.principal.IsAdmin {
		job.Error = ""
	}
	return job
}

// VisibleJobsParams filters a job listing.
type VisibleJobsParams struct {
	Access Access
	Jobs   []jobutil.Job
}

// VisibleJobsResult is the jobs the principal may see.
type VisibleJobsResult struct {
	Jobs []jobutil.Job
}

// VisibleJobs keeps the jobs CanSeeJob shows, each through RedactJob. It never
// returns a nil slice, so an empty listing serializes as [].
func VisibleJobs(params VisibleJobsParams) VisibleJobsResult {
	kept := make([]jobutil.Job, 0, len(params.Jobs))
	for _, job := range params.Jobs {
		if params.Access.CanSeeJob(job) {
			kept = append(kept, params.Access.RedactJob(job))
		}
	}
	return VisibleJobsResult{Jobs: kept}
}

// ErrCreatorInactive reports a job whose creator's account was deleted or is
// no longer active, so the job can't run as them.
var ErrCreatorInactive = errors.New("the account that queued this job can no longer sign in")

// LoadCreatorParams loads the access a job runs with.
type LoadCreatorParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	Storage  *storageutil.StorageService
	// UserID is the job's creator, 0 for none.
	UserID int64
}

// LoadCreator loads the access of the account that queued a job, with its
// status and role as they are now, since a job always runs as its creator,
// whoever retried it. A job with no creator runs as System. A creator whose
// account is gone or not active gets ErrCreatorInactive.
func LoadCreator(params LoadCreatorParams) (LoadResult, error) {
	if params.UserID == 0 {
		return Load(LoadParams{Ctx: params.Ctx, Principal: System})
	}
	if params.Database == nil {
		return LoadResult{}, ErrNoDatabase
	}
	user, err := params.Database.Queries.GetUserByID(params.Ctx, params.UserID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && user.Status != authutil.StatusActive) {
		return LoadResult{}, ErrCreatorInactive
	}
	if err != nil {
		return LoadResult{}, err
	}
	return Load(LoadParams{
		Ctx:       params.Ctx,
		Database:  params.Database,
		Storage:   params.Storage,
		Principal: Principal{UserID: user.ID, IsAdmin: user.IsAdmin != 0},
	})
}

// AccountReadsParams checks other accounts' access to paths.
type AccountReadsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	Storage  *storageutil.StorageService
}

// AccountReads returns a check of whether an account may read a path, for
// work one account does on rows other accounts own (#4185). Each account's
// access is loaded once, on its first check. An account that is gone or no
// longer active reads nothing.
func AccountReads(params AccountReadsParams) func(userID int64, serial, p string) (bool, error) {
	loaded := map[int64]Access{}
	return func(userID int64, serial, p string) (bool, error) {
		access, ok := loaded[userID]
		if !ok {
			result, err := LoadCreator(LoadCreatorParams{
				Ctx: params.Ctx, Database: params.Database, Storage: params.Storage, UserID: userID,
			})
			if errors.Is(err, ErrCreatorInactive) {
				// The zero principal is denied everything.
				result, err = LoadResult{}, nil
			}
			if err != nil {
				return false, err
			}
			access = result.Access
			loaded[userID] = access
		}
		return access.Check(serial, p, Read).Readable, nil
	}
}

// ParseLevel reads a level's spelling, as the path_access table stores it and
// the sharing API accepts it. Anything else is None.
func ParseLevel(s string) Level {
	switch s {
	case "read":
		return Read
	case "write":
		return Write
	case "owner":
		return Owner
	default:
		return None
	}
}

// The sharing sentinels' text is written for the app to show, so handlers send
// it out unwrapped (#1911).
var (
	// ErrShareNotFound reports a path the caller can't read, so they may not
	// learn whether it exists.
	ErrShareNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no file or folder is at that path")
	// ErrShareForbidden reports a caller who can read a path but doesn't own it.
	ErrShareForbidden error = serverutil.NewHttpError(http.StatusForbidden, "only the owner or an admin can change sharing")
	// ErrTrashShare reports a path in the trash.
	ErrTrashShare error = serverutil.NewHttpError(http.StatusBadRequest, "items in the trash can't be shared")
	// ErrSelfOwner reports a non-admin changing or removing their own owner
	// row, which could lock them out.
	ErrSelfOwner error = serverutil.NewHttpError(http.StatusBadRequest, "you can't remove your own ownership; ask another owner or an admin")
	// ErrInheritedGrant reports removing access that only a parent folder
	// gives.
	ErrInheritedGrant error = serverutil.NewHttpError(http.StatusConflict, "that access comes from a parent folder; change it there")
	// ErrGrantNotFound reports removing access nobody granted.
	ErrGrantNotFound error = serverutil.NewHttpError(http.StatusNotFound, "that account or group doesn't have access to this item")
	// ErrGrantTarget reports a grant naming no principal, or both kinds.
	ErrGrantTarget error = serverutil.NewHttpError(http.StatusBadRequest, "choose one account or group")
	// ErrPrincipalNotFound reports a grant to an account that is missing or not
	// active, or to a group that doesn't exist.
	ErrPrincipalNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no active account or group has that id")
	// ErrInvalidLevel reports a level other than read, write or owner.
	ErrInvalidLevel error = serverutil.NewHttpError(http.StatusBadRequest, "access is read, write or owner")
	// ErrStructuralShare reports a grant on the users or groups folder itself.
	// Access is additive down the tree, so one there would reach every home or
	// every group folder at once (#2016).
	ErrStructuralShare error = serverutil.NewHttpError(http.StatusBadRequest, "the users and groups folders can't be shared; share a folder inside them instead")
)

// Grant is one principal's access to a path, as the sharing sheet shows it.
type Grant struct {
	// UserID is set for a grant to an account.
	UserID int64 `json:"userId,omitempty"`
	// GroupID is set for a grant to a group.
	GroupID int64 `json:"groupId,omitempty"`
	// Name is the account's username or the group's name.
	Name string `json:"name"`
	// Builtin marks the everyone group.
	Builtin bool `json:"builtin"`
	// Level is read, write or owner.
	Level string `json:"level"`
	// From is the path the row is on. A grant whose From is not the path
	// asked about is inherited from that folder, and is changed there.
	From string `json:"from"`
}

// GrantsResult is who may reach a path, for a caller who manages its sharing.
type GrantsResult struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	// CanManage is whether the caller may change the grants. Only a caller who
	// may manage sees them at all, so it is true in every result.
	CanManage bool `json:"canManage"`
	// CanGrantOwner is whether the caller may grant, change or revoke owner.
	// Every owner may, so it equals CanManage.
	CanGrantOwner bool `json:"canGrantOwner"`
	// Grants lists the rows on the path, then one inherited grant per principal
	// holding the highest level any parent folder gives it.
	Grants []Grant `json:"grants"`
}

// ListGrantsParams asks who may reach a path.
type ListGrantsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// Access is the caller's access as loaded for the request.
	Access       Access
	DeviceSerial string
	Path         string
}

// ListGrants lists a path's grants for an owner of it or an admin. A caller who
// can't read the path gets ErrShareNotFound, one who can but doesn't own it
// ErrShareForbidden, and a path in the trash ErrTrashShare.
func ListGrants(params ListGrantsParams) (GrantsResult, error) {
	if params.Database == nil {
		return GrantsResult{}, ErrNoDatabase
	}
	rel, err := ShareablePath(params.Access, params.DeviceSerial, params.Path)
	if err != nil {
		return GrantsResult{}, err
	}
	rows, err := params.Database.Queries.ListPathAccessOnAncestors(params.Ctx, db.ListPathAccessOnAncestorsParams{
		DeviceSerial: params.DeviceSerial,
		RelPath:      rel,
	})
	if err != nil {
		return GrantsResult{}, err
	}
	return GrantsResult{
		DeviceSerial:  params.DeviceSerial,
		RelPath:       rel,
		CanManage:     true,
		CanGrantOwner: true,
		Grants:        grantsFromRows(rows, rel),
	}, nil
}

// SetGrantParams grants one principal a level on a path. Exactly one of UserID
// and GroupID is set.
type SetGrantParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears access_changed for the path. Nil skips it.
	EventBus *eventbus.Bus
	// Access is the caller's access as loaded for the request.
	Access       Access
	DeviceSerial string
	Path         string
	UserID       int64
	GroupID      int64
	Level        Level
}

// SetGrant adds or changes a principal's row on a path and returns the path's
// grants as they now stand. It answers to the same callers ListGrants does, and
// any of them may grant owner. A non-admin may not change their own owner row
// on the path (ErrSelfOwner). The account must be active and the group must
// exist; a grant a parent folder already covers is still recorded. Nobody,
// admins included, may grant on the users or groups folder itself
// (ErrStructuralShare).
func SetGrant(params SetGrantParams) (GrantsResult, error) {
	if (params.UserID == 0) == (params.GroupID == 0) {
		return GrantsResult{}, ErrGrantTarget
	}
	if params.Level < Read || params.Level > Owner {
		return GrantsResult{}, ErrInvalidLevel
	}
	if isStructuralRoot(params.DeviceSerial, params.Path) {
		return GrantsResult{}, ErrStructuralShare
	}
	if params.Database == nil {
		return GrantsResult{}, ErrNoDatabase
	}
	rel, err := ShareablePath(params.Access, params.DeviceSerial, params.Path)
	if err != nil {
		return GrantsResult{}, err
	}
	queries := params.Database.Queries
	if err := ensurePrincipal(params.Ctx, queries, params.UserID, params.GroupID); err != nil {
		return GrantsResult{}, err
	}
	if params.Level != Owner {
		if err := ensureNotSelfOwner(params.Ctx, queries, params.Access.principal, params.DeviceSerial, rel, params.UserID); err != nil {
			return GrantsResult{}, err
		}
	}

	if params.UserID != 0 {
		err = queries.SetUserPathAccess(params.Ctx, db.SetUserPathAccessParams{
			DeviceSerial: params.DeviceSerial,
			RelPath:      rel,
			UserID:       sql.NullInt64{Int64: params.UserID, Valid: true},
			Level:        params.Level.String(),
		})
	} else {
		err = queries.SetGroupPathAccess(params.Ctx, db.SetGroupPathAccessParams{
			DeviceSerial: params.DeviceSerial,
			RelPath:      rel,
			GroupID:      sql.NullInt64{Int64: params.GroupID, Valid: true},
			Level:        params.Level.String(),
		})
	}
	if err != nil {
		return GrantsResult{}, err
	}
	publishAccessChanged(params.EventBus, params.DeviceSerial, rel)
	return ListGrants(ListGrantsParams{Ctx: params.Ctx, Database: params.Database, Access: params.Access, DeviceSerial: params.DeviceSerial, Path: rel})
}

// RevokeGrantParams removes one principal's row on a path. Exactly one of
// UserID and GroupID is set.
type RevokeGrantParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears access_changed for the path. Nil skips it.
	EventBus *eventbus.Bus
	// Access is the caller's access as loaded for the request.
	Access       Access
	DeviceSerial string
	Path         string
	UserID       int64
	GroupID      int64
}

// RevokeGrant removes a principal's row on a path and returns the path's grants
// as they now stand. It answers to the same callers ListGrants does. Access a
// parent folder gives can't be removed on the path (ErrInheritedGrant), a
// principal with no access at all is ErrGrantNotFound, and a non-admin may not
// remove their own owner row (ErrSelfOwner). An admin or another owner may
// remove the last owner row.
func RevokeGrant(params RevokeGrantParams) (GrantsResult, error) {
	if (params.UserID == 0) == (params.GroupID == 0) {
		return GrantsResult{}, ErrGrantTarget
	}
	if params.Database == nil {
		return GrantsResult{}, ErrNoDatabase
	}
	rel, err := ShareablePath(params.Access, params.DeviceSerial, params.Path)
	if err != nil {
		return GrantsResult{}, err
	}
	queries := params.Database.Queries
	if err := ensureNotSelfOwner(params.Ctx, queries, params.Access.principal, params.DeviceSerial, rel, params.UserID); err != nil {
		return GrantsResult{}, err
	}

	var deleted int64
	if params.UserID != 0 {
		deleted, err = queries.DeleteUserPathAccess(params.Ctx, db.DeleteUserPathAccessParams{
			UserID:       sql.NullInt64{Int64: params.UserID, Valid: true},
			DeviceSerial: params.DeviceSerial,
			RelPath:      rel,
		})
	} else {
		deleted, err = queries.DeleteGroupPathAccess(params.Ctx, db.DeleteGroupPathAccessParams{
			GroupID:      sql.NullInt64{Int64: params.GroupID, Valid: true},
			DeviceSerial: params.DeviceSerial,
			RelPath:      rel,
		})
	}
	if err != nil {
		return GrantsResult{}, err
	}
	if deleted == 0 {
		result, err := ListGrants(ListGrantsParams{Ctx: params.Ctx, Database: params.Database, Access: params.Access, DeviceSerial: params.DeviceSerial, Path: rel})
		if err != nil {
			return GrantsResult{}, err
		}
		for _, grant := range result.Grants {
			if grant.UserID == params.UserID && grant.GroupID == params.GroupID {
				return GrantsResult{}, ErrInheritedGrant
			}
		}
		return GrantsResult{}, ErrGrantNotFound
	}
	publishAccessChanged(params.EventBus, params.DeviceSerial, rel)
	return ListGrants(ListGrantsParams{Ctx: params.Ctx, Database: params.Database, Access: params.Access, DeviceSerial: params.DeviceSerial, Path: rel})
}

// PrincipalUser is an account something can be shared with.
type PrincipalUser struct {
	ID       int64  `json:"id"`
	Username string `json:"username"`
}

// PrincipalGroup is a group something can be shared with.
type PrincipalGroup struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
	// Builtin marks the everyone group.
	Builtin bool `json:"builtin"`
}

// ListPrincipalsParams asks who something can be shared with.
type ListPrincipalsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
}

// ListPrincipalsResult is every active account by username and every group,
// everyone first. Neither slice is nil.
type ListPrincipalsResult struct {
	Users  []PrincipalUser  `json:"users"`
	Groups []PrincipalGroup `json:"groups"`
}

// ListPrincipals lists who something can be shared with (#1911). Any signed-in
// account may ask, so it carries names only: no status, role or membership.
func ListPrincipals(params ListPrincipalsParams) (ListPrincipalsResult, error) {
	if params.Database == nil {
		return ListPrincipalsResult{}, ErrNoDatabase
	}
	users, err := params.Database.Queries.ListActiveUsers(params.Ctx)
	if err != nil {
		return ListPrincipalsResult{}, err
	}
	groups, err := params.Database.Queries.ListGroups(params.Ctx)
	if err != nil {
		return ListPrincipalsResult{}, err
	}
	result := ListPrincipalsResult{
		Users:  make([]PrincipalUser, 0, len(users)),
		Groups: make([]PrincipalGroup, 0, len(groups)),
	}
	for _, user := range users {
		result.Users = append(result.Users, PrincipalUser{ID: user.ID, Username: user.Username})
	}
	for _, group := range groups {
		result.Groups = append(result.Groups, PrincipalGroup{ID: group.ID, Name: group.Name, Builtin: group.Builtin != 0})
	}
	return result, nil
}

// SharedItem is the root of one ad-hoc share, as the file browser's Shared
// with me shortcut lists them.
type SharedItem struct {
	// DeviceSerial names the device; empty is the internal one.
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	// Level is read, write or owner.
	Level string `json:"level"`
	// Owner is the username of the account, or the name of the group, that
	// owns the item. It is empty when no owner row covers the path.
	Owner string `json:"owner"`
}

// ListSharedWithMeParams asks what somebody else shared with the caller.
type ListSharedWithMeParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// Access is the caller's access as loaded for the request.
	Access Access
	// Username is the caller's own, so their home can be left out. An empty
	// one leaves every home in, which is the honest answer for a caller whose
	// name is not known.
	Username string
}

// ListSharedWithMeResult is the shares, ordered by device then path. The slice
// is never nil, so an empty answer serializes as [].
type ListSharedWithMeResult struct {
	Items []SharedItem `json:"items"`
}

// ListSharedWithMe lists the roots of what has been shared with the caller
// (#2139): the paths they were granted, minus the ones the file browser
// already reaches another way.
//
// Left out are their own home and everything inside it, which My files opens;
// every group folder and its contents, which Groups opens; the users and
// groups folders themselves, which carry structure rather than content; the
// device root; the trash; and a grant inside another grant, since opening the
// outer one reaches it.
//
// An admin bypasses the access table and has no rows loaded, so their answer
// is always empty: every path is theirs through All files.
func ListSharedWithMe(params ListSharedWithMeParams) (ListSharedWithMeResult, error) {
	if params.Database == nil {
		return ListSharedWithMeResult{}, ErrNoDatabase
	}
	items := sharedRoots(params.Access.levels, params.Username)
	for i, item := range items {
		// ponytail: one query per share, and a caller has a handful. Fold the
		// owner into one read over every root if that stops being true.
		rows, err := params.Database.Queries.ListPathAccessOnAncestors(params.Ctx, db.ListPathAccessOnAncestorsParams{
			DeviceSerial: item.DeviceSerial,
			RelPath:      item.RelPath,
		})
		if err != nil {
			return ListSharedWithMeResult{}, err
		}
		items[i].Owner = ownerName(rows)
	}
	return ListSharedWithMeResult{Items: items}, nil
}

// CacheCapacity is how many accounts a [Cache] holds by default. One pushed
// out only loads again on its next change.
const CacheCapacity = 1024

// Cache shares each account's access between every event stream the account
// has open (#2764). An account or access change reaches every open stream, and
// without it each one would query the database for itself: thousands of
// queries for one role change, all on the one shared connection. With it,
// the account's rows load once per change and every stream reads that.
//
// It is keyed by account and versioned by the event bus's sequence numbers.
// Nothing invalidates it: a stream asks for its account as of the event it is
// handling, and anything loaded before that event was published is reloaded.
// So a revoked grant is gone from the answer for the event that announced it,
// and from everything the stream filters after it.
type Cache struct {
	mu         sync.Mutex
	limit      int
	generation uint64
	entries    map[int64]*list.Element // of *cacheEntry
	order      *list.List              // front is most recently used
	flights    map[int64]*cacheFlight
	refills    atomic.Uint64
}

// CacheParams configures a Cache. A zero field takes its default.
type CacheParams struct {
	// Capacity defaults to CacheCapacity.
	Capacity int
}

// NewCache returns an empty Cache.
func NewCache(params CacheParams) *Cache {
	limit := params.Capacity
	if limit <= 0 {
		limit = CacheCapacity
	}
	return &Cache{
		limit:   limit,
		entries: map[int64]*list.Element{},
		order:   list.New(),
		flights: map[int64]*cacheFlight{},
	}
}

// CacheGetParams asks for one account as of one event.
type CacheGetParams struct {
	// Ctx bounds the wait. The load itself is shared, so it outlives a caller
	// that stops waiting.
	Ctx context.Context
	// Database holds the account and its rows. Nil fails the load.
	Database *db.DatabaseSqlc
	// Storage lists the attached devices. Nil denies every non-admin
	// everything, as it does for Load.
	Storage *storageutil.StorageService
	// Bus is the bus the event came from; its sequence number versions a load.
	Bus    *eventbus.Bus
	UserID int64
	// Seq is the event's sequence number. The answer is loaded after it was
	// published.
	Seq uint64
}

// CacheGetResult is the account as of the event.
type CacheGetResult struct {
	// Active reports whether the account exists and may sign in.
	Active bool
	// Access is the account's access in the role it holds now, which may not
	// be the one a stream connected with.
	Access Access
}

// Get answers for the account as loaded after params.Seq was published. A
// snapshot that new is returned as it is; otherwise every caller waiting for
// the account shares one load. A failed load is returned to everyone waiting
// on it and kept by no one.
func (c *Cache) Get(params CacheGetParams) (CacheGetResult, error) {
	c.mu.Lock()
	if el, ok := c.entries[params.UserID]; ok {
		if entry := el.Value.(*cacheEntry); entry.seq >= params.Seq {
			c.order.MoveToFront(el)
			c.mu.Unlock()
			return entry.result, nil
		}
	}
	flight, ok := c.flights[params.UserID]
	if !ok || flight.seq < params.Seq {
		// Read the bus before loading: every event up to here was published
		// after its change committed, so the load sees all of them.
		seq := params.Seq
		if params.Bus != nil {
			seq = max(seq, params.Bus.Seq())
		}
		flight = &cacheFlight{seq: seq, generation: c.generation, done: make(chan struct{})}
		c.flights[params.UserID] = flight
		go c.refill(params, flight)
	}
	c.mu.Unlock()

	select {
	case <-flight.done:
		return flight.result, flight.err
	case <-params.Ctx.Done():
		return CacheGetResult{}, params.Ctx.Err()
	}
}

// Invalidate drops every cached account snapshot and detaches in-flight
// refills so the next Get reloads fresh state from the database (#2965).
func (c *Cache) Invalidate() {
	if c == nil {
		return
	}
	c.mu.Lock()
	c.generation++
	clear(c.entries)
	c.order.Init()
	clear(c.flights)
	c.mu.Unlock()
}

// Refills is how many times the cache has gone to the database.
func (c *Cache) Refills() uint64 {
	return c.refills.Load()
}

// feedReaches reports whether a feed event for owner, or for audience when it
// is set, reaches userID. System sessions (userID 0) get none.
func feedReaches(owner int64, audience []int64, userID int64) bool {
	if userID == 0 {
		return false
	}
	if audience != nil {
		return slices.Contains(audience, userID)
	}
	return owner == userID
}
