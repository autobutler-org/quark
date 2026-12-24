// Package visibilityutil holds each account's archive and private collection
// for photos (#3499): marks that take a photo out of the marking account's
// everyday view without touching the file, its album items, or any other
// account's view. An admin who did not mark a photo sees it as before.
//
// An archived photo is out of the account's library, its month sections and
// its photo search, and out of the duplicates review. It stays in every album
// it already belongs to, Favorites included, until the account removes it
// there.
//
// A private photo is out of all of that and out of the account's albums,
// favorites listing and album exports as well. Its bytes (thumbnail, preview,
// metadata, download) are refused to that account until it re-enters its
// password, which unlocks the private collection for one session for
// UnlockWindow. Other accounts are never affected.
//
// Marks follow their photo when it moves, into the trash and back out, and
// are dropped when it is deleted for good: accessutil.MoveRows and
// accessutil.DeleteRows carry them with the access rows.
package visibilityutil

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

// The two marks. A photo can carry both; each is removed on its own.
const (
	StateArchived = "archived"
	StatePrivate  = "private"
)

// The collections a photo listing can ask for: the everyday library, the
// archive, or the private collection.
const (
	CollectionLibrary  = ""
	CollectionArchived = "archived"
	CollectionPrivate  = "private"
)

// UnlockWindow is how long one password re-entry keeps a session's private
// collection open.
const UnlockWindow = 10 * time.Minute

// MaxPhotosPerMark caps how many photos one MarkPhotos call names.
const MaxPhotosPerMark = 1000

var (
	// ErrLocked reports a request that needs the private collection open on a
	// session where it is locked.
	ErrLocked = errors.New("the private collection is locked")
	// ErrUnknownState reports a mark that is neither archived nor private.
	ErrUnknownState = errors.New("unknown visibility state")
	// ErrUnknownCollection reports a collection that is none of the three.
	ErrUnknownCollection = errors.New("unknown photo collection")
	// ErrNoSession reports an unlock asked for without a session to unlock,
	// as with HTTP Basic auth.
	ErrNoSession = errors.New("the private collection can only be unlocked from a signed-in session")
	// ErrTooManyPhotos reports a MarkPhotos call over MaxPhotosPerMark.
	ErrTooManyPhotos = errors.New("too many photos in one request")
)

// Photo names one photo by device serial and path.
type Photo struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
}

// View is one account's marks for one request. The zero View hides nothing,
// which is what a caller without a database, or background work acting as
// nobody, gets.
type View struct {
	archived map[photoKey]bool
	private  map[photoKey]bool
	unlocked bool
}

// PrivateView returns a locked View that hides relPaths on serial from public
// or unauthenticated serving (such as expiring share links, #1338).
func PrivateView(serial string, relPaths []string) View {
	if len(relPaths) == 0 {
		return View{}
	}
	private := make(map[photoKey]bool, len(relPaths))
	for _, rel := range relPaths {
		private[keyOf(serial, rel)] = true
	}
	return View{private: private}
}

// Archived reports whether the account archived the photo.
func (v View) Archived(serial, relPath string) bool {
	return v.archived[keyOf(serial, relPath)]
}

// Private reports whether the account put the photo in its private
// collection.
func (v View) Private(serial, relPath string) bool {
	return v.private[keyOf(serial, relPath)]
}

// Unlocked reports whether the private collection is open on this request.
func (v View) Unlocked() bool {
	return v.unlocked
}

// HasPrivate reports whether the account has any private photo at all, so a
// caller can keep a fast path that never looks at a photo for an account
// that has none.
func (v View) HasPrivate() bool {
	return len(v.private) > 0
}

// InLibrary reports whether the photo belongs in the account's everyday
// library, month sections and photo search: neither archived nor private.
func (v View) InLibrary(serial, relPath string) bool {
	k := keyOf(serial, relPath)
	return !v.archived[k] && !v.private[k]
}

// InAlbums reports whether the photo is listed in, and counted by, the
// account's albums. An archived photo stays in the albums it is in; a private
// one is out of them, unlocked or not, so a slideshow or a frame playing an
// album never shows it.
func (v View) InAlbums(serial, relPath string) bool {
	return !v.private[keyOf(serial, relPath)]
}

// Servable reports whether the photo's bytes and details may be served to
// the account on this request: anything but a private photo while the
// private collection is locked.
func (v View) Servable(serial, relPath string) bool {
	return v.unlocked || !v.private[keyOf(serial, relPath)]
}

// InCollection reports whether the photo is listed in collection: the
// library (InLibrary), the archive (archived and not private: a private photo
// is listed only in the private collection), or the private collection.
func (v View) InCollection(collection, serial, relPath string) bool {
	k := keyOf(serial, relPath)
	switch collection {
	case CollectionArchived:
		return v.archived[k] && !v.private[k]
	case CollectionPrivate:
		return v.private[k]
	}
	return !v.archived[k] && !v.private[k]
}

// ParseCollection reads the collection query parameter: "" (the library),
// "archived" or "private". Anything else is ErrUnknownCollection.
func ParseCollection(raw string) (string, error) {
	switch raw {
	case CollectionLibrary, CollectionArchived, CollectionPrivate:
		return raw, nil
	}
	return "", ErrUnknownCollection
}

// LoadParams names the account whose marks to read.
type LoadParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	// Unlocked opens the private collection for the request.
	Unlocked bool
}

// LoadResult is the account's view.
type LoadResult struct {
	View View
}

// Load reads every mark the account holds. A household library is thousands
// of photos at most and an account marks a fraction of them, so the whole set
// is one query per request.
func Load(params LoadParams) (LoadResult, error) {
	view := View{unlocked: params.Unlocked}
	if params.Queries == nil || params.UserID == 0 {
		return LoadResult{View: view}, nil
	}
	rows, err := params.Queries.ListPhotoVisibility(params.Ctx, params.UserID)
	if err != nil {
		return LoadResult{}, fmt.Errorf("list photo visibility: %w", err)
	}
	for _, row := range rows {
		k := keyOf(row.DeviceSerial, row.RelPath)
		switch row.State {
		case StateArchived:
			if view.archived == nil {
				view.archived = map[photoKey]bool{}
			}
			view.archived[k] = true
		case StatePrivate:
			if view.private == nil {
				view.private = map[photoKey]bool{}
			}
			view.private[k] = true
		}
	}
	return LoadResult{View: view}, nil
}

// LoadRequest is Load for the signed-in caller of c. The private collection
// is open when the caller's session unlocked it, and on a download token
// issued while it was (the middleware puts that on the context as
// "privateUnlocked"). A request with no signed-in caller gets the zero View,
// and so does one without a database.
func LoadRequest(c *gin.Context, database *db.DatabaseSqlc, unlocks *UnlockStore) (View, error) {
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	if database == nil || principal.UserID == 0 {
		return View{}, nil
	}
	tokenUnlocked, _ := ctxutil.Get[bool](c, "privateUnlocked")
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	result, err := Load(LoadParams{
		Ctx:      c.Request.Context(),
		Queries:  database.Queries,
		UserID:   principal.UserID,
		Unlocked: tokenUnlocked || unlocks.IsUnlocked(sessionID, principal.UserID),
	})
	return result.View, err
}

// MarkPhotosParams adds or removes one mark on a batch of photos for one
// account. The caller has already checked that the account can read each
// photo.
type MarkPhotosParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	View    View
	State   string
	// Marked adds the mark when true and removes it when false.
	Marked bool
	Photos []Photo
}

// MarkPhotosResult is empty: marking reports nothing but an error.
type MarkPhotosResult struct{}

// MarkPhotos adds or removes State on every photo, for UserID alone. Removing
// a mark deletes its row, so the photo's visibility is exactly what it was
// before the mark. Taking a photo out of the private collection needs the
// collection unlocked (ErrLocked), so a signed-in device left lying around
// cannot reveal it; putting one in never does. Marking a photo already
// marked, or removing a mark it does not carry, is not an error.
func MarkPhotos(params MarkPhotosParams) (MarkPhotosResult, error) {
	if params.State != StateArchived && params.State != StatePrivate {
		return MarkPhotosResult{}, ErrUnknownState
	}
	if len(params.Photos) > MaxPhotosPerMark {
		return MarkPhotosResult{}, ErrTooManyPhotos
	}
	if params.State == StatePrivate && !params.Marked && !params.View.Unlocked() {
		return MarkPhotosResult{}, ErrLocked
	}
	for _, photo := range params.Photos {
		relPath := accessutil.Canonical(photo.RelPath)
		var err error
		if params.Marked {
			err = params.Queries.MarkPhotoVisibility(params.Ctx, db.MarkPhotoVisibilityParams{
				UserID: params.UserID, DeviceSerial: photo.Serial, RelPath: relPath, State: params.State,
			})
		} else {
			err = params.Queries.UnmarkPhotoVisibility(params.Ctx, db.UnmarkPhotoVisibilityParams{
				UserID: params.UserID, DeviceSerial: photo.Serial, RelPath: relPath, State: params.State,
			})
		}
		if err != nil {
			return MarkPhotosResult{}, fmt.Errorf("mark %q %s: %w", relPath, params.State, err)
		}
	}
	return MarkPhotosResult{}, nil
}

// CarryMarksParams gives a new copy of a photo the account's marks on the
// photo it was made from.
type CarryMarksParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	// View is the account's marks, From's among them.
	View   View
	Serial string
	// From is the photo copied, To the copy.
	From, To string
}

// CarryMarksResult is empty; the copy's marks are in the table.
type CarryMarksResult struct{}

// CarryMarks marks a copy archived or private when the photo it was made
// from is, so a copy of a private photo is private too. Every mark is tried;
// the error joins those that failed.
func CarryMarks(params CarryMarksParams) (CarryMarksResult, error) {
	var errs []error
	for _, state := range []string{StateArchived, StatePrivate} {
		marked := params.View.Archived(params.Serial, params.From)
		if state == StatePrivate {
			marked = params.View.Private(params.Serial, params.From)
		}
		if !marked {
			continue
		}
		_, err := MarkPhotos(MarkPhotosParams{
			Ctx: params.Ctx, Queries: params.Queries, UserID: params.UserID, View: params.View,
			State: state, Marked: true, Photos: []Photo{{Serial: params.Serial, RelPath: params.To}},
		})
		if err != nil {
			errs = append(errs, fmt.Errorf("carry %s to %s: %w", state, params.To, err))
		}
	}
	return CarryMarksResult{}, errors.Join(errs...)
}

// UnlockStore remembers which sessions have their private collection open,
// in memory: a restart locks every one, which errs the safe way. It is keyed
// by session id and bound to the account, so a session token reused under
// another account unlocks nothing.
type UnlockStore struct {
	mu       sync.Mutex
	sessions map[string]unlockEntry
	now      func() time.Time
	window   time.Duration
}

// NewUnlockStoreParams tunes a store; the zero value is the real clock and
// UnlockWindow.
type NewUnlockStoreParams struct {
	Now    func() time.Time
	Window time.Duration
}

// NewUnlockStore returns an empty store.
func NewUnlockStore(params NewUnlockStoreParams) *UnlockStore {
	store := &UnlockStore{sessions: map[string]unlockEntry{}, now: params.Now, window: params.Window}
	if store.now == nil {
		store.now = time.Now
	}
	if store.window <= 0 {
		store.window = UnlockWindow
	}
	return store
}

// IsUnlocked reports whether the session unlocked the account's private
// collection within the window. A nil store, or an empty session id, is
// locked.
func (s *UnlockStore) IsUnlocked(sessionID string, userID int64) bool {
	if s == nil || sessionID == "" {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	entry, ok := s.sessions[sessionID]
	return ok && entry.userID == userID && s.now().Before(entry.until)
}

// ExpiresAt is when the session's unlock ends, and the zero time when it is
// locked.
func (s *UnlockStore) ExpiresAt(sessionID string, userID int64) time.Time {
	if !s.IsUnlocked(sessionID, userID) {
		return time.Time{}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.sessions[sessionID].until
}

// Lock closes the session's private collection now.
func (s *UnlockStore) Lock(sessionID string) {
	if s == nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.sessions, sessionID)
}

// UnlockParams re-checks the caller's password and opens the private
// collection on their session.
type UnlockParams struct {
	Ctx       context.Context
	Queries   db.Querier
	Store     *UnlockStore
	Username  string
	UserID    int64
	SessionID string
	// Password is the auth key the app derives from the login password, as
	// sign-in sends it.
	Password string
}

// UnlockResult says when the unlock ends.
type UnlockResult struct {
	ExpiresAt time.Time
}

// Unlock opens the private collection on SessionID for UnlockWindow once
// Password checks out. It returns authutil's errors for a wrong password
// (ErrIncorrectPassword) or an old app (ErrAppTooOld), and ErrNoSession when
// the request came without a session. The caller rate-limits it, as it does
// every other password re-check.
func Unlock(params UnlockParams) (UnlockResult, error) {
	if params.SessionID == "" || params.Store == nil {
		return UnlockResult{}, ErrNoSession
	}
	if _, err := authutil.VerifyPassword(params.Ctx, authutil.VerifyPasswordParams{
		Queries:  params.Queries,
		Username: params.Username,
		Password: params.Password,
	}); err != nil {
		return UnlockResult{}, err
	}
	return UnlockResult{ExpiresAt: params.Store.unlock(params.SessionID, params.UserID)}, nil
}
