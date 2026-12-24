package albums

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"slices"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
)

// Share role spellings stored in photo_album_shares and exchanged over HTTP.
const (
	// ShareRoleViewer lets a household member open the album and view or
	// download its photos, without changing the album.
	ShareRoleViewer = "viewer"
	// ShareRoleContributor lets a household member view the album and add or
	// remove photos in it, while keeping album management with the owner.
	ShareRoleContributor = "contributor"
)

// AlbumRole is how much a caller may do with one photo album (#1952). Roles are
// ordered so a higher role includes everything a lower role permits.
type AlbumRole int

const (
	// RoleNone denies access; handlers answer 404 so non-members cannot probe
	// album IDs.
	RoleNone AlbumRole = iota
	// RoleViewer allows reading the album and its photos.
	RoleViewer
	// RoleContributor allows RoleViewer plus adding and removing photos.
	RoleContributor
	// RoleOwner allows full control of the album, including sharing, renaming,
	// moving, cover/order, and deletion.
	RoleOwner
)

// String returns the wire role for a recipient ("viewer" or "contributor"), or
// empty for other roles.
func (r AlbumRole) String() string {
	switch r {
	case RoleViewer:
		return ShareRoleViewer
	case RoleContributor:
		return ShareRoleContributor
	default:
		return ""
	}
}

// ParseShareRole parses a wire share role. Empty defaults to ShareRoleViewer
// (view-only by default). Any other unrecognized spelling returns RoleNone.
func ParseShareRole(raw string) AlbumRole {
	switch raw {
	case "", ShareRoleViewer:
		return RoleViewer
	case ShareRoleContributor:
		return RoleContributor
	default:
		return RoleNone
	}
}

// Sharing errors mapped directly to HTTP responses.
var (
	// ErrShareForbidden reports a non-owner trying to view or change album
	// sharing.
	ErrShareForbidden error = serverutil.NewHttpError(http.StatusForbidden, "only the album owner can change sharing")
	// ErrAlbumReadOnly reports a recipient trying to perform an action their role
	// does not allow.
	ErrAlbumReadOnly error = serverutil.NewHttpError(http.StatusForbidden, "you do not have permission to change this album")
	// ErrAlbumNotShareable reports trying to share a system album (Favorites,
	// To-Do) or a rule-based collection.
	ErrAlbumNotShareable error = serverutil.NewHttpError(http.StatusForbidden, "only regular photo albums can be shared")
	// ErrShareSelf reports the owner trying to share an album with themselves.
	ErrShareSelf error = serverutil.NewHttpError(http.StatusBadRequest, "you already own this album")
	// ErrInvalidShareRole reports a role other than viewer or contributor.
	ErrInvalidShareRole error = serverutil.NewHttpError(http.StatusBadRequest, "role must be viewer or contributor")
	// ErrShareUserNotFound reports sharing with a missing or inactive account.
	ErrShareUserNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no active account has that id")
	// ErrShareNotFound reports revoking a share that does not exist.
	ErrShareNotFound error = serverutil.NewHttpError(http.StatusNotFound, "that account does not have access to this album")
)

// AlbumAccess is the album row together with the caller's role on it.
type AlbumAccess struct {
	Album         db.PhotoAlbum
	OwnerUsername string
	Role          AlbumRole
}

// ShareableAlbum reports whether album may be shared with other accounts:
// ordinary user albums only, never Favorites, To-Do, or rule-based collections.
func ShareableAlbum(album db.PhotoAlbum) bool {
	return !album.SmartType.Valid && !album.Rules.Valid
}

// ResolveAlbumAccess loads albumID and resolves userID's role on it (#1952).
// Admins receive no implicit bypass (#3437, #1912): an account that neither
// owns the album nor holds a row in photo_album_shares gets RoleNone.
func ResolveAlbumAccess(ctx context.Context, q db.Querier, userID, albumID int64) (AlbumAccess, error) {
	if userID == 0 {
		return AlbumAccess{Role: RoleNone}, nil
	}
	row, err := q.GetAlbumByID(ctx, albumID)
	if errors.Is(err, sql.ErrNoRows) {
		return AlbumAccess{Role: RoleNone}, nil
	}
	if err != nil {
		return AlbumAccess{}, err
	}
	album := photoAlbumFromRow(row)
	if album.UserID.Valid && album.UserID.Int64 == userID {
		return AlbumAccess{
			Album:         album,
			OwnerUsername: row.OwnerUsername,
			Role:          RoleOwner,
		}, nil
	}
	if row.OwnerStatus != authutil.StatusActive || !ShareableAlbum(album) {
		return AlbumAccess{Role: RoleNone}, nil
	}
	share, err := q.GetAlbumShare(ctx, db.GetAlbumShareParams{
		AlbumID: albumID,
		UserID:  userID,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return AlbumAccess{Role: RoleNone}, nil
	}
	if err != nil {
		return AlbumAccess{}, err
	}
	role := ParseShareRole(share.Role)
	if role == RoleNone {
		return AlbumAccess{Role: RoleNone}, nil
	}
	return AlbumAccess{
		Album:         album,
		OwnerUsername: row.OwnerUsername,
		Role:          role,
	}, nil
}

// AlbumShareJSON is one household member's access to an album.
type AlbumShareJSON struct {
	UserID    int64  `json:"userId"`
	Username  string `json:"username"`
	Role      string `json:"role" enum:"viewer,contributor"`
	CreatedAt string `json:"createdAt"`
}

// AlbumSharesResponse lists everyone an album is currently shared with.
type AlbumSharesResponse struct {
	AlbumID int64            `json:"albumId"`
	Shares  []AlbumShareJSON `json:"shares"`
}

// ListShares returns everyone albumID is shared with. Only the album owner may
// call it; a recipient gets ErrShareForbidden and a non-member gets sql.ErrNoRows.
func ListShares(ctx context.Context, q db.Querier, callerID, albumID int64) (AlbumSharesResponse, error) {
	if err := requireShareOwner(ctx, q, callerID, albumID); err != nil {
		return AlbumSharesResponse{}, err
	}
	return readSharesResponse(ctx, q, albumID)
}

// SetShareParams grants or updates one household member's role on an album.
type SetShareParams struct {
	Queries      db.Querier
	EventBus     *eventbus.Bus
	CallerID     int64
	AlbumID      int64
	TargetUserID int64
	Role         string
}

// SetShare adds or updates a household member's share on an album (defaulting
// to viewer when Role is empty), publishes albums_changed to the album's
// audience, and returns the updated share list.
func SetShare(ctx context.Context, params SetShareParams) (AlbumSharesResponse, error) {
	role := ParseShareRole(params.Role)
	if role == RoleNone {
		return AlbumSharesResponse{}, ErrInvalidShareRole
	}
	if err := requireShareOwner(ctx, params.Queries, params.CallerID, params.AlbumID); err != nil {
		return AlbumSharesResponse{}, err
	}
	if params.TargetUserID == params.CallerID {
		return AlbumSharesResponse{}, ErrShareSelf
	}
	user, err := params.Queries.GetUserByID(ctx, params.TargetUserID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && user.Status != authutil.StatusActive) {
		return AlbumSharesResponse{}, ErrShareUserNotFound
	}
	if err != nil {
		return AlbumSharesResponse{}, err
	}
	if _, err := params.Queries.UpsertAlbumShare(ctx, db.UpsertAlbumShareParams{
		AlbumID:  params.AlbumID,
		UserID:   params.TargetUserID,
		Role:     role.String(),
		SharedBy: sql.NullInt64{Int64: params.CallerID, Valid: true},
	}); err != nil {
		return AlbumSharesResponse{}, err
	}
	publishAlbumChanged(ctx, params.Queries, params.EventBus, params.AlbumID)
	return readSharesResponse(ctx, params.Queries, params.AlbumID)
}

// RevokeShareParams removes one household member's access to an album.
type RevokeShareParams struct {
	Queries      db.Querier
	EventBus     *eventbus.Bus
	CallerID     int64
	AlbumID      int64
	TargetUserID int64
}

// RevokeShare stops sharing an album with TargetUserID, publishes
// albums_changed to the album's audience (including the removed member so
// their open sessions drop it immediately), and returns the remaining shares.
func RevokeShare(ctx context.Context, params RevokeShareParams) (AlbumSharesResponse, error) {
	if err := requireShareOwner(ctx, params.Queries, params.CallerID, params.AlbumID); err != nil {
		return AlbumSharesResponse{}, err
	}
	audience := albumAudience(ctx, params.Queries, params.AlbumID, params.TargetUserID)
	deleted, err := params.Queries.DeleteAlbumShare(ctx, db.DeleteAlbumShareParams{
		AlbumID: params.AlbumID,
		UserID:  params.TargetUserID,
	})
	if err != nil {
		return AlbumSharesResponse{}, err
	}
	if deleted == 0 {
		return AlbumSharesResponse{}, ErrShareNotFound
	}
	publishAlbumChangedAudience(params.EventBus, params.AlbumID, audience)
	return readSharesResponse(ctx, params.Queries, params.AlbumID)
}

// requireShareOwner verifies callerID owns a shareable album.
func requireShareOwner(ctx context.Context, q db.Querier, callerID, albumID int64) error {
	acc, err := ResolveAlbumAccess(ctx, q, callerID, albumID)
	if err != nil {
		return err
	}
	switch acc.Role {
	case RoleNone:
		return sql.ErrNoRows
	case RoleOwner:
		if !ShareableAlbum(acc.Album) {
			return ErrAlbumNotShareable
		}
		return nil
	default:
		return ErrShareForbidden
	}
}

func readSharesResponse(ctx context.Context, q db.Querier, albumID int64) (AlbumSharesResponse, error) {
	rows, err := q.ListAlbumShares(ctx, albumID)
	if err != nil {
		return AlbumSharesResponse{}, err
	}
	shares := make([]AlbumShareJSON, 0, len(rows))
	for _, row := range rows {
		shares = append(shares, AlbumShareJSON{
			UserID:    row.UserID,
			Username:  row.Username,
			Role:      row.Role,
			CreatedAt: sqlutil.FormatTime(row.CreatedAt),
		})
	}
	return AlbumSharesResponse{AlbumID: albumID, Shares: shares}, nil
}

func photoAlbumFromRow(row db.GetAlbumByIDRow) db.PhotoAlbum {
	return db.PhotoAlbum{
		ID:            row.ID,
		Name:          row.Name,
		ParentID:      row.ParentID,
		CreatedAt:     row.CreatedAt,
		UpdatedAt:     row.UpdatedAt,
		SmartType:     row.SmartType,
		UserID:        row.UserID,
		Rules:         row.Rules,
		AutoAdd:       row.AutoAdd,
		AutoAddPaused: row.AutoAddPaused,
		CoverItemID:   row.CoverItemID,
	}
}

func photoAlbumFromSharedRow(row db.ListSharedAlbumsForUserRow) db.PhotoAlbum {
	return db.PhotoAlbum{
		ID:            row.ID,
		Name:          row.Name,
		ParentID:      sql.NullInt64{},
		CreatedAt:     row.CreatedAt,
		UpdatedAt:     row.UpdatedAt,
		SmartType:     row.SmartType,
		UserID:        row.UserID,
		Rules:         row.Rules,
		AutoAdd:       row.AutoAdd,
		AutoAddPaused: row.AutoAddPaused,
		CoverItemID:   row.CoverItemID,
	}
}

// ownerPrivateFilter builds a predicate that returns true for paths marked
// private by ownerUserID, so a shared album never exposes photos its owner
// keeps in their private collection (#1952).
func ownerPrivateFilter(ctx context.Context, q db.Querier, ownerUserID int64) (func(serial, relPath string) bool, error) {
	if ownerUserID == 0 {
		return nil, nil
	}
	rows, err := q.ListPrivatePhotoPathsForUser(ctx, ownerUserID)
	if err != nil {
		return nil, err
	}
	if len(rows) == 0 {
		return nil, nil
	}
	private := make(map[string]map[string]struct{})
	for _, row := range rows {
		rel := accessutil.Canonical(row.RelPath)
		paths, ok := private[row.DeviceSerial]
		if !ok {
			paths = make(map[string]struct{})
			private[row.DeviceSerial] = paths
		}
		paths[rel] = struct{}{}
	}
	return func(serial, relPath string) bool {
		_, ok := private[serial][accessutil.Canonical(relPath)]
		return ok
	}, nil
}

// albumAudience reads the owner and every recipient of albumID, plus any extra
// accounts (such as a recipient about to be removed).
func albumAudience(ctx context.Context, q db.Querier, albumID int64, extra ...int64) []int64 {
	raw, err := q.ListAlbumAudience(ctx, albumID)
	if err != nil {
		return nil
	}
	audience := make([]int64, 0, len(raw)+len(extra))
	for _, id := range raw {
		if id.Valid && id.Int64 != 0 && !slices.Contains(audience, id.Int64) {
			audience = append(audience, id.Int64)
		}
	}
	for _, id := range extra {
		if id != 0 && !slices.Contains(audience, id) {
			audience = append(audience, id)
		}
	}
	return audience
}

func publishAlbumChanged(ctx context.Context, q db.Querier, bus *eventbus.Bus, albumID int64, extra ...int64) {
	if bus == nil {
		return
	}
	audience := albumAudience(ctx, q, albumID, extra...)
	publishAlbumChangedAudience(bus, albumID, audience)
}

func publishAlbumChangedAudience(bus *eventbus.Bus, albumID int64, audience []int64) {
	if bus == nil || len(audience) == 0 {
		return
	}
	bus.Publish(eventbus.Event{
		Kind: eventbus.EventAlbumsChanged,
		Data: eventbus.AlbumsChanged{
			AlbumID:  albumID,
			Audience: audience,
		},
	})
}
