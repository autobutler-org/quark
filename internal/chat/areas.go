package chat

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
)

const (
	// MaxAreaNameLength caps a household area's trimmed name, in characters (#3560).
	MaxAreaNameLength = 48

	// MaxAreaRequestBytes caps an area management request's JSON body.
	MaxAreaRequestBytes = 64 << 10
)

var (
	// ErrAreaNotFound reports an area id that does not exist on the server.
	ErrAreaNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no area has that id")
	// ErrInvalidAreaName reports an area name that is empty, over 48 characters,
	// or contains control characters once trimmed.
	ErrInvalidAreaName error = serverutil.NewHttpError(http.StatusBadRequest, "an area name has 1 to 48 characters and no line breaks or tabs")
	// ErrAreaNameTaken reports an area name another area already uses, ignoring case.
	ErrAreaNameTaken error = serverutil.NewHttpError(http.StatusConflict, "an area with that name already exists")
	// ErrInvalidAreaOrder reports a reorder list that omits, duplicates, or
	// invents an area id on the server.
	ErrInvalidAreaOrder error = serverutil.NewHttpError(http.StatusBadRequest, "areaIds must list every area on this chat once")
	// ErrInvalidAreaPosition reports a negative area position or a non-zero
	// area position on an ungrouped channel.
	ErrInvalidAreaPosition error = serverutil.NewHttpError(http.StatusBadRequest, "area position must be 0 or greater on a channel in an area")
	// ErrDefaultChannelArea reports putting general into an area.
	ErrDefaultChannelArea error = serverutil.NewHttpError(http.StatusBadRequest, "the general channel stays at the top and can't be moved into an area")
	// ErrDirectChannelArea reports putting a direct message into an area.
	ErrDirectChannelArea error = serverutil.NewHttpError(http.StatusBadRequest, "a direct message can't be placed in an area")
)

// Area is one named household grouping of channels on the Quark's chat home (#3560).
type Area struct {
	ID       int64  `json:"id"`
	Name     string `json:"name"`
	Position int32  `json:"position"`
}

// ListAreasParams asks for the caller's household areas.
type ListAreasParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
}

// ListAreasResult lists areas in display order and whether the caller can
// create, rename, reorder or delete areas.
type ListAreasResult struct {
	Areas     []Area `json:"areas"`
	CanManage bool   `json:"canManage"`
}

// CanManageAreas reports whether principal may create, rename, reorder and
// delete household areas on the Quark's chat server (#3560, #5535): an admin,
// or an account holding manage_channel on at least one named channel there.
func CanManageAreas(ctx context.Context, database *db.DatabaseSqlc, principal accessutil.Principal) (bool, error) {
	if database == nil {
		return false, accessutil.ErrNoDatabase
	}
	serverID, err := database.Queries.GetChatServerID(ctx)
	if err != nil {
		return false, err
	}
	return canManageAreas(ctx, database.Queries, serverID, principal)
}

func canManageAreas(ctx context.Context, queries db.Querier, serverID int64, principal accessutil.Principal) (bool, error) {
	if principal.IsAdmin {
		return true, nil
	}
	if principal.UserID == 0 {
		return false, nil
	}
	return queries.UserHasChatChannelPermission(ctx, db.UserHasChatChannelPermissionParams{
		ServerID: serverID,
		UserID:   sql.NullInt64{Int64: principal.UserID, Valid: true},
		PermMask: int64(PermManageChannel),
	})
}

// ListAreas returns household areas ordered by (position, id) (#3560, #5535).
// Managers receive every area so newly created empty areas can be populated;
// ordinary readers receive only areas containing at least one channel visible
// to them.
func ListAreas(params ListAreasParams) (ListAreasResult, error) {
	if params.Database == nil {
		return ListAreasResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	serverID, err := queries.GetChatServerID(params.Ctx)
	if err != nil {
		return ListAreasResult{}, err
	}
	canManage, err := canManageAreas(params.Ctx, queries, serverID, params.Principal)
	if err != nil {
		return ListAreasResult{}, err
	}
	var rows []db.ChatChannelArea
	if canManage {
		rows, err = queries.ListChatChannelAreas(params.Ctx, serverID)
	} else {
		rows, err = queries.ListVisibleChatChannelAreasForUser(params.Ctx, db.ListVisibleChatChannelAreasForUserParams{
			ServerID: serverID,
			UserID:   sql.NullInt64{Int64: params.Principal.UserID, Valid: true},
		})
	}
	if err != nil {
		return ListAreasResult{}, err
	}
	areas := make([]Area, 0, len(rows))
	for _, row := range rows {
		areas = append(areas, areaFromRow(row))
	}
	return ListAreasResult{Areas: areas, CanManage: canManage}, nil
}

// CreateAreaParams creates a new household area at the end of the server's order.
type CreateAreaParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_areas_changed. Nil skips it.
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	Name      string
}

// CreateArea adds a new household area at the next position on the chat server (#5535).
func CreateArea(params CreateAreaParams) (Area, error) {
	if params.Database == nil {
		return Area{}, accessutil.ErrNoDatabase
	}
	if err := requireAreaManager(params.Ctx, params.Database.Queries, params.Principal); err != nil {
		return Area{}, err
	}
	name, err := validateAreaName(params.Name)
	if err != nil {
		return Area{}, err
	}
	var row db.ChatChannelArea
	err = db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		serverID, err := tx.LockChatServerForAreas(params.Ctx)
		if err != nil {
			return err
		}
		row, err = tx.CreateChatChannelArea(params.Ctx, db.CreateChatChannelAreaParams{
			ServerID: serverID,
			Name:     name,
		})
		return err
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return Area{}, ErrAreaNameTaken
	}
	if err != nil {
		return Area{}, err
	}
	publishAreasChanged(params.EventBus)
	return areaFromRow(row), nil
}

// RenameAreaParams renames an existing household area.
type RenameAreaParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	AreaID    int64
	Name      string
}

// RenameArea updates an area's name (#5535).
func RenameArea(params RenameAreaParams) (Area, error) {
	if params.Database == nil {
		return Area{}, accessutil.ErrNoDatabase
	}
	if err := requireAreaManager(params.Ctx, params.Database.Queries, params.Principal); err != nil {
		return Area{}, err
	}
	if params.AreaID <= 0 {
		return Area{}, ErrAreaNotFound
	}
	name, err := validateAreaName(params.Name)
	if err != nil {
		return Area{}, err
	}
	row, err := params.Database.Queries.RenameChatChannelArea(params.Ctx, db.RenameChatChannelAreaParams{
		ID:   params.AreaID,
		Name: name,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return Area{}, ErrAreaNotFound
	}
	if sqlutil.IsUniqueConstraintErr(err) {
		return Area{}, ErrAreaNameTaken
	}
	if err != nil {
		return Area{}, err
	}
	publishAreasChanged(params.EventBus)
	return areaFromRow(row), nil
}

// ReorderAreasParams atomically reorders every area on the chat server.
type ReorderAreasParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	AreaIDs   []int64
}

// ReorderAreas assigns positions 0..N-1 to the server's areas in the given order (#5535).
func ReorderAreas(params ReorderAreasParams) (ListAreasResult, error) {
	if params.Database == nil {
		return ListAreasResult{}, accessutil.ErrNoDatabase
	}
	if err := requireAreaManager(params.Ctx, params.Database.Queries, params.Principal); err != nil {
		return ListAreasResult{}, err
	}
	var ordered []Area
	err := db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		serverID, err := tx.LockChatServerForAreas(params.Ctx)
		if err != nil {
			return err
		}
		existing, err := tx.ListChatChannelAreas(params.Ctx, serverID)
		if err != nil {
			return err
		}
		if len(params.AreaIDs) != len(existing) {
			return ErrInvalidAreaOrder
		}
		byID := make(map[int64]db.ChatChannelArea, len(existing))
		for _, row := range existing {
			byID[row.ID] = row
		}
		seen := make(map[int64]struct{}, len(params.AreaIDs))
		ordered = make([]Area, 0, len(params.AreaIDs))
		for i, id := range params.AreaIDs {
			row, ok := byID[id]
			if !ok {
				return ErrInvalidAreaOrder
			}
			if _, dup := seen[id]; dup {
				return ErrInvalidAreaOrder
			}
			seen[id] = struct{}{}
			pos := int32(i)
			if err := tx.SetChatChannelAreaPosition(params.Ctx, db.SetChatChannelAreaPositionParams{
				ID:       id,
				ServerID: serverID,
				Position: pos,
			}); err != nil {
				return err
			}
			ordered = append(ordered, Area{ID: row.ID, Name: row.Name, Position: pos})
		}
		return nil
	})
	if err != nil {
		return ListAreasResult{}, err
	}
	publishAreasChanged(params.EventBus)
	return ListAreasResult{Areas: ordered, CanManage: true}, nil
}

// DeleteAreaParams deletes a household area, leaving its channels ungrouped.
type DeleteAreaParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	EventBus  *eventbus.Bus
	Principal accessutil.Principal
	AreaID    int64
}

// DeleteArea removes an area without deleting any channel (#3560, #5535);
// channels in the area revert to ungrouped via ON DELETE SET NULL.
func DeleteArea(params DeleteAreaParams) error {
	if params.Database == nil {
		return accessutil.ErrNoDatabase
	}
	if err := requireAreaManager(params.Ctx, params.Database.Queries, params.Principal); err != nil {
		return err
	}
	if params.AreaID <= 0 {
		return ErrAreaNotFound
	}
	err := db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		if err := tx.ResetChatChannelsAreaPosition(params.Ctx, sql.NullInt64{Int64: params.AreaID, Valid: true}); err != nil {
			return err
		}
		deleted, err := tx.DeleteChatChannelArea(params.Ctx, params.AreaID)
		if err != nil {
			return err
		}
		if deleted == 0 {
			return ErrAreaNotFound
		}
		return nil
	})
	if err != nil {
		return err
	}
	publishAreasChanged(params.EventBus)
	return nil
}

func requireAreaManager(ctx context.Context, queries db.Querier, principal accessutil.Principal) error {
	if principal.UserID == 0 && !principal.IsAdmin {
		return accessutil.ErrPrincipalNotFound
	}
	serverID, err := queries.GetChatServerID(ctx)
	if err != nil {
		return err
	}
	ok, err := canManageAreas(ctx, queries, serverID, principal)
	if err != nil {
		return err
	}
	if !ok {
		return ErrForbidden
	}
	return nil
}

func validateAreaName(raw string) (string, error) {
	name := strings.TrimSpace(raw)
	if name == "" || utf8.RuneCountInString(name) > MaxAreaNameLength || strings.ContainsFunc(name, unicode.IsControl) {
		return "", ErrInvalidAreaName
	}
	return name, nil
}

func areaFromRow(row db.ChatChannelArea) Area {
	return Area{
		ID:       row.ID,
		Name:     row.Name,
		Position: row.Position,
	}
}

func publishAreasChanged(bus *eventbus.Bus) {
	if bus == nil {
		return
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventChatAreasChanged})
}

func resolveChannelArea(
	ctx context.Context,
	queries db.Querier,
	serverID int64,
	currentAreaID sql.NullInt64,
	currentPos int32,
	isDefault bool,
	areaID *int64,
	clearArea bool,
	areaPos *int32,
) (sql.NullInt64, int32, error) {
	if isDefault {
		if (areaID != nil && *areaID != 0) || areaPos != nil {
			return sql.NullInt64{}, 0, ErrDefaultChannelArea
		}
		return sql.NullInt64{}, 0, nil
	}
	if clearArea && areaID != nil && *areaID != 0 {
		return sql.NullInt64{}, 0, ErrInvalidAreaPosition
	}
	nextAreaID := currentAreaID
	nextPos := currentPos
	switch {
	case clearArea || (areaID != nil && *areaID == 0):
		nextAreaID = sql.NullInt64{}
		nextPos = 0
	case areaID != nil:
		if *areaID < 0 {
			return sql.NullInt64{}, 0, ErrAreaNotFound
		}
		area, err := queries.GetChatChannelArea(ctx, *areaID)
		if errors.Is(err, sql.ErrNoRows) || (err == nil && area.ServerID != serverID) {
			return sql.NullInt64{}, 0, ErrAreaNotFound
		}
		if err != nil {
			return sql.NullInt64{}, 0, err
		}
		if !currentAreaID.Valid || currentAreaID.Int64 != *areaID {
			nextPos = 0
		}
		nextAreaID = sql.NullInt64{Int64: *areaID, Valid: true}
	}
	if areaPos != nil {
		if *areaPos < 0 || (!nextAreaID.Valid && *areaPos != 0) {
			return sql.NullInt64{}, 0, ErrInvalidAreaPosition
		}
		nextPos = *areaPos
	}
	return nextAreaID, nextPos, nil
}
