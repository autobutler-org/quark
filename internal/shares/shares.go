package shares

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"errors"
	"fmt"
	"net/http"
	"path"
	"time"

	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"golang.org/x/crypto/bcrypt"
)

const (
	// PublicPrefix is the unauthenticated URL prefix serving share links.
	PublicPrefix = "/s/"

	// LinkKindDownload marks a read-only file/folder share link served at /s/<token>.
	LinkKindDownload = "download"

	// LinkKindGuestUpload marks a write-only album upload link served at /u/<token>.
	LinkKindGuestUpload = "guest_upload"

	// DefaultExpirySeconds is 7 days — the safe default when no expiry is specified.
	DefaultExpirySeconds int64 = 7 * 24 * 60 * 60

	// MaxExpirySeconds caps explicit durations at 1 year (pass 0 for never).
	MaxExpirySeconds int64 = 365 * 24 * 60 * 60

	// ExpiredRetention is how long an expired link stays listed (returning 410
	// Gone to visitors and allowing the owner to extend it) before periodic
	// cleanup permanently removes the row.
	ExpiredRetention = 30 * 24 * time.Hour

	tokenRandomBytes = 32
	maxPasswordBytes = 72
)

var (
	errInvalidBody     error = serverutil.NewHttpError(http.StatusBadRequest, "invalid share link request")
	errInvalidID       error = serverutil.NewHttpError(http.StatusBadRequest, "invalid share link id")
	errInvalidExpiry   error = serverutil.NewHttpError(http.StatusBadRequest, "choose an expiry up to 1 year, or never")
	errMissingExpiry   error = serverutil.NewHttpError(http.StatusBadRequest, "choose when the link should expire")
	errPasswordTooLong error = serverutil.NewHttpError(http.StatusBadRequest, "password must be 72 characters or fewer")
	errTooBroad        error = serverutil.NewHttpError(http.StatusBadRequest, "a whole device, home or group folder can't be shared with a link; share a file or folder inside it instead")
	errInTrash         error = serverutil.NewHttpError(http.StatusBadRequest, "items in the trash can't be shared with a link")
	errNotFound        error = serverutil.NewHttpError(http.StatusNotFound, "share link not found")
	errForbidden       error = serverutil.NewHttpError(http.StatusForbidden, "only the link's creator, an owner, or an admin can change this link")
)

// ShareLink is one expiring public share link as the management API returns it.
// PasswordHash is never exposed.
type ShareLink struct {
	ID                int64      `json:"id"`
	Path              string     `json:"path"`
	DeviceSerial      string     `json:"deviceSerial"`
	RelPath           string     `json:"relPath"`
	Name              string     `json:"name"`
	IsDir             bool       `json:"isDir"`
	HasPassword       bool       `json:"hasPassword"`
	ExpiresAt         *time.Time `json:"expiresAt"`
	Expired           bool       `json:"expired"`
	CreatedAt         time.Time  `json:"createdAt"`
	LastAccessedAt    *time.Time `json:"lastAccessedAt"`
	AccessCount       int64      `json:"accessCount"`
	CreatedBy         int64      `json:"createdBy"`
	CreatedByUsername string     `json:"createdByUsername"`
}

// ListResult wraps a slice of share links.
type ListResult struct {
	Items []ShareLink `json:"items"`
}

// CreateParams holds inputs for creating a new expiring public share link.
type CreateParams struct {
	Access           accessutil.Access
	DeviceSerial     string
	RelPath          string
	ExpiresInSeconds *int64
	Password         string
}

// Create creates a new expiring public share link for a file or folder.
func Create(ctx context.Context, deps Deps, params CreateParams) (ShareLink, error) {
	rel, err := accessutil.ShareablePath(params.Access, params.DeviceSerial, params.RelPath)
	if err != nil {
		return ShareLink{}, err
	}
	if storageutil.IsTrashPath(rel) {
		return ShareLink{}, errInTrash
	}
	if IsBroadRoot(params.DeviceSerial, rel) {
		return ShareLink{}, errTooBroad
	}

	fsys, err := vfs.FilesFS(deps.VFSRegistry, params.DeviceSerial)
	if err != nil {
		return ShareLink{}, targetError(err)
	}
	info, err := fsys.Stat(ctx, rel)
	if err != nil {
		return ShareLink{}, targetError(err)
	}

	now := deps.now()
	expiresAt, err := ResolveExpiry(now, params.ExpiresInSeconds, true)
	if err != nil {
		return ShareLink{}, err
	}

	passwordHash, err := hashPassword(params.Password)
	if err != nil {
		return ShareLink{}, err
	}

	token, err := GenerateToken()
	if err != nil {
		return ShareLink{}, fmt.Errorf("generate share token: %w", err)
	}

	created, err := deps.Database.Queries.CreateShareLink(ctx, db.CreateShareLinkParams{
		Token:        token,
		DeviceSerial: params.DeviceSerial,
		RelPath:      rel,
		CreatedBy:    params.Access.Principal().UserID,
		PasswordHash: passwordHash,
		ExpiresAt:    expiresAt,
	})
	if err != nil {
		return ShareLink{}, err
	}

	row, err := deps.Database.Queries.GetShareLinkByID(ctx, created.ID)
	if err != nil {
		return ShareLink{}, err
	}

	PublishChanged(deps.EventBus, eventbus.ShareLinksChanged{
		LinkID:       row.ID,
		DeviceSerial: row.DeviceSerial,
		RelPath:      row.RelPath,
		UserID:       row.CreatedBy,
	})
	return fromJoinedRow(now, info.IsDir, row.ID, row.Token, row.DeviceSerial, row.RelPath,
		row.CreatedBy, row.CreatedByUsername, row.PasswordHash, row.ExpiresAt,
		row.CreatedAt, row.LastAccessedAt, row.AccessCount), nil
}

// List returns share links either for one exact path (requiring path ownership
// or admin access) or across the caller's own links (or all links for an admin).
func List(ctx context.Context, deps Deps, access accessutil.Access, serial, relPath string) (ListResult, error) {
	now := deps.now()
	if relPath != "" {
		rel, err := accessutil.ShareablePath(access, serial, relPath)
		if err != nil {
			return ListResult{}, err
		}
		rows, err := deps.Database.Queries.ListShareLinksByPath(ctx, db.ListShareLinksByPathParams{
			DeviceSerial: serial,
			RelPath:      rel,
		})
		if err != nil {
			return ListResult{}, err
		}
		isDir := statIsDir(ctx, deps.VFSRegistry, serial, rel)
		items := make([]ShareLink, 0, len(rows))
		for _, row := range rows {
			items = append(items, fromJoinedRow(now, isDir, row.ID, row.Token, row.DeviceSerial, row.RelPath,
				row.CreatedBy, row.CreatedByUsername, row.PasswordHash, row.ExpiresAt,
				row.CreatedAt, row.LastAccessedAt, row.AccessCount))
		}
		return ListResult{Items: items}, nil
	}

	if access.Principal().IsAdmin {
		rows, err := deps.Database.Queries.ListAllShareLinks(ctx)
		if err != nil {
			return ListResult{}, err
		}
		items := make([]ShareLink, 0, len(rows))
		for _, row := range rows {
			isDir := statIsDir(ctx, deps.VFSRegistry, row.DeviceSerial, row.RelPath)
			items = append(items, fromJoinedRow(now, isDir, row.ID, row.Token, row.DeviceSerial, row.RelPath,
				row.CreatedBy, row.CreatedByUsername, row.PasswordHash, row.ExpiresAt,
				row.CreatedAt, row.LastAccessedAt, row.AccessCount))
		}
		return ListResult{Items: items}, nil
	}

	rows, err := deps.Database.Queries.ListShareLinksByUser(ctx, access.Principal().UserID)
	if err != nil {
		return ListResult{}, err
	}
	items := make([]ShareLink, 0, len(rows))
	for _, row := range rows {
		isDir := statIsDir(ctx, deps.VFSRegistry, row.DeviceSerial, row.RelPath)
		items = append(items, fromJoinedRow(now, isDir, row.ID, row.Token, row.DeviceSerial, row.RelPath,
			row.CreatedBy, row.CreatedByUsername, row.PasswordHash, row.ExpiresAt,
			row.CreatedAt, row.LastAccessedAt, row.AccessCount))
	}
	return ListResult{Items: items}, nil
}

// UpdateExpiry changes or extends a share link's expiration time. Passing 0
// clears the expiry so the link never expires; a positive value sets a new
// deadline from now.
func UpdateExpiry(ctx context.Context, deps Deps, access accessutil.Access, id int64, expiresInSeconds *int64) (ShareLink, error) {
	if id <= 0 {
		return ShareLink{}, errInvalidID
	}
	existing, err := deps.Database.Queries.GetShareLinkByID(ctx, id)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && existing.Kind != LinkKindDownload) {
		return ShareLink{}, errNotFound
	}
	if err != nil {
		return ShareLink{}, err
	}
	if !canManageLink(access, existing.CreatedBy, existing.DeviceSerial, existing.RelPath) {
		return ShareLink{}, errForbidden
	}

	now := deps.now()
	expiresAt, err := ResolveExpiry(now, expiresInSeconds, false)
	if err != nil {
		return ShareLink{}, err
	}

	updated, err := deps.Database.Queries.UpdateShareLinkExpiry(ctx, db.UpdateShareLinkExpiryParams{
		ID:        id,
		ExpiresAt: expiresAt,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return ShareLink{}, errNotFound
	}
	if err != nil {
		return ShareLink{}, err
	}

	PublishChanged(deps.EventBus, eventbus.ShareLinksChanged{
		LinkID:       updated.ID,
		DeviceSerial: updated.DeviceSerial,
		RelPath:      updated.RelPath,
		UserID:       updated.CreatedBy,
	})
	isDir := statIsDir(ctx, deps.VFSRegistry, updated.DeviceSerial, updated.RelPath)
	return fromJoinedRow(now, isDir, updated.ID, updated.Token, updated.DeviceSerial, updated.RelPath,
		updated.CreatedBy, existing.CreatedByUsername, updated.PasswordHash, updated.ExpiresAt,
		updated.CreatedAt, updated.LastAccessedAt, updated.AccessCount), nil
}

// Revoke deletes a share link immediately so it stops working at once. An
// admin removing a link somebody else made is added to the audit log (#5416),
// so its creator can see who removed it.
func Revoke(ctx context.Context, deps Deps, access accessutil.Access, id int64) error {
	if id <= 0 {
		return errInvalidID
	}
	existing, err := deps.Database.Queries.GetShareLinkByID(ctx, id)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && existing.Kind != LinkKindDownload) {
		return errNotFound
	}
	if err != nil {
		return err
	}
	if !canManageLink(access, existing.CreatedBy, existing.DeviceSerial, existing.RelPath) {
		return errForbidden
	}

	deleted, err := deps.Database.Queries.DeleteShareLink(ctx, id)
	if err != nil {
		return err
	}
	if deleted == 0 {
		return errNotFound
	}
	if p := access.Principal(); p.IsAdmin && p.UserID != existing.CreatedBy {
		audit.Log(ctx, deps.Database.Queries, audit.Entry{
			Actor:  audit.AccountWithID(ctx, deps.Database.Queries, p.UserID),
			Target: audit.Account{ID: existing.CreatedBy, Username: existing.CreatedByUsername},
			Action: audit.ActionShareLinkAdminRevoked,
			Scope:  "share_link:" + path.Base(existing.RelPath),
		})
	}

	PublishChanged(deps.EventBus, eventbus.ShareLinksChanged{
		LinkID:       existing.ID,
		DeviceSerial: existing.DeviceSerial,
		RelPath:      existing.RelPath,
		UserID:       existing.CreatedBy,
	})
	return nil
}

// PurgeExpiredParams configures expired share-link cleanup.
type PurgeExpiredParams struct {
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
	// Retention is how long expired links stay around (answering 410 Gone and
	// remaining extendable) before deletion. Zero defaults to ExpiredRetention.
	Retention time.Duration
	// Now overrides time.Now in tests.
	Now func() time.Time
}

// PurgeExpiredResult reports how many expired links were removed.
type PurgeExpiredResult struct {
	Purged int
}

// PurgeExpired deletes share links whose expiry passed more than Retention ago
// and notifies affected accounts so open lists refresh.
func PurgeExpired(ctx context.Context, params PurgeExpiredParams) (PurgeExpiredResult, error) {
	if params.Database == nil {
		return PurgeExpiredResult{}, nil
	}
	now := time.Now().UTC()
	if params.Now != nil {
		now = params.Now().UTC()
	}
	retention := params.Retention
	if retention <= 0 {
		retention = ExpiredRetention
	}
	cutoff := now.Add(-retention)
	removed, err := params.Database.Queries.DeleteExpiredShareLinks(ctx, sql.NullTime{
		Time:  cutoff,
		Valid: true,
	})
	if err != nil {
		return PurgeExpiredResult{}, err
	}
	if len(removed) > 0 && params.EventBus != nil {
		notified := make(map[int64]bool, len(removed))
		for _, row := range removed {
			if notified[row.CreatedBy] {
				continue
			}
			notified[row.CreatedBy] = true
			PublishChanged(params.EventBus, eventbus.ShareLinksChanged{
				UserID: row.CreatedBy,
			})
		}
	}
	return PurgeExpiredResult{Purged: len(removed)}, nil
}

// IsBroadRoot reports whether serial/rel points at a whole device, a home root,
// a group root, or the top-level users/groups folders that must never be
// exposed through a public link.
func IsBroadRoot(serial, rel string) bool {
	return rel == "" || accessutil.IsHomeRoot(serial, rel) || accessutil.IsGroupRoot(serial, rel) ||
		(serial == "" && (rel == authutil.UsersDirName || rel == authutil.GroupsDirName))
}

func canManageLink(access accessutil.Access, createdBy int64, serial, relPath string) bool {
	p := access.Principal()
	if p.IsAdmin || (p.UserID != 0 && p.UserID == createdBy) {
		return true
	}
	return access.Check(serial, relPath, accessutil.Owner).Allowed
}

// ResolveExpiry computes a link's expiration timestamp from now and an optional
// duration in seconds. When allowDefault is true and seconds is nil, it uses
// DefaultExpirySeconds (7 days). Zero clears the expiry (never expires).
func ResolveExpiry(now time.Time, seconds *int64, allowDefault bool) (sql.NullTime, error) {
	var secs int64
	if seconds == nil {
		if !allowDefault {
			return sql.NullTime{}, errMissingExpiry
		}
		secs = DefaultExpirySeconds
	} else {
		secs = *seconds
	}
	if secs < 0 || secs > MaxExpirySeconds {
		return sql.NullTime{}, errInvalidExpiry
	}
	if secs == 0 {
		return sql.NullTime{}, nil
	}
	return sql.NullTime{
		Time:  now.Add(time.Duration(secs) * time.Second).UTC(),
		Valid: true,
	}, nil
}

func hashPassword(password string) (string, error) {
	if password == "" {
		return "", nil
	}
	if len(password) > maxPasswordBytes {
		return "", errPasswordTooLong
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return "", fmt.Errorf("hash share password: %w", err)
	}
	return string(hash), nil
}

// GenerateToken produces a 256-bit cryptographically random URL-safe token for
// public share and guest upload links.
func GenerateToken() (string, error) {
	buf := make([]byte, tokenRandomBytes)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(buf), nil
}

func targetError(err error) error {
	if errors.Is(err, vfs.ErrNotFound) {
		return accessutil.ErrShareNotFound
	}
	return err
}

func statIsDir(ctx context.Context, registry vfs.Registry, serial, rel string) bool {
	if registry == nil {
		return false
	}
	fsys, err := vfs.FilesFS(registry, serial)
	if err != nil {
		return false
	}
	info, err := fsys.Stat(ctx, rel)
	if err != nil {
		return false
	}
	return info.IsDir
}

// PublishChanged notifies connected sessions that a share or guest upload link
// changed.
func PublishChanged(bus *eventbus.Bus, data eventbus.ShareLinksChanged) {
	if bus == nil {
		return
	}
	bus.Publish(eventbus.Event{
		Kind:         eventbus.EventShareLinksChanged,
		DeviceSerial: data.DeviceSerial,
		Data:         data,
	})
}

// IsExpiredAt reports whether a nullable expiry deadline has passed at now.
func IsExpiredAt(now time.Time, expiresAt sql.NullTime) bool {
	return expiresAt.Valid && !now.Before(expiresAt.Time)
}

func fromJoinedRow(
	now time.Time,
	isDir bool,
	id int64,
	token, deviceSerial, relPath string,
	createdBy int64,
	createdByUsername, passwordHash string,
	expiresAt sql.NullTime,
	createdAt time.Time,
	lastAccessedAt sql.NullTime,
	accessCount int64,
) ShareLink {
	var expPtr *time.Time
	if expiresAt.Valid {
		t := expiresAt.Time.UTC()
		expPtr = &t
	}
	var lastPtr *time.Time
	if lastAccessedAt.Valid {
		t := lastAccessedAt.Time.UTC()
		lastPtr = &t
	}
	return ShareLink{
		ID:                id,
		Path:              PublicPrefix + token,
		DeviceSerial:      deviceSerial,
		RelPath:           relPath,
		Name:              path.Base(relPath),
		IsDir:             isDir,
		HasPassword:       passwordHash != "",
		ExpiresAt:         expPtr,
		Expired:           IsExpiredAt(now, expiresAt),
		CreatedAt:         createdAt.UTC(),
		LastAccessedAt:    lastPtr,
		AccessCount:       accessCount,
		CreatedBy:         createdBy,
		CreatedByUsername: createdByUsername,
	}
}
