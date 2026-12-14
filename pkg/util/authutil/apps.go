package authutil

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"slices"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Stable ids for every everyday drawer app (#4113, #4115, #4116).
const (
	AppFiles    = "files"
	AppPhotos   = "photos"
	AppCalendar = "calendar"
	AppDocs     = "docs"
	AppSheets   = "sheets"
	AppSlides   = "slides"
	AppBooks    = "books"
	AppChat     = "chat"
	AppVault    = "vault"
)

// grantableApps lists every everyday drawer app id in canonical order
// (#4113, #4116).
var grantableApps = []string{
	AppFiles,
	AppPhotos,
	AppCalendar,
	AppDocs,
	AppSheets,
	AppSlides,
	AppBooks,
	AppChat,
	AppVault,
}

// ErrInvalidApp refuses an unknown grantable app id (#4116).
var ErrInvalidApp error = serverutil.NewHttpError(http.StatusBadRequest, "unknown app id")

// ErrAppNotGranted is answered when a signed-in account calls an app it is
// not granted (#4115). It is a plain sentence with no stack, path, or grant
// list so clients can show it directly.
var ErrAppNotGranted = errors.New("your account does not have access to this app")

// AllApps returns every grantable app id in canonical order.
func AllApps() []string {
	return slices.Clone(grantableApps)
}

// ValidateApps checks that every id in apps is a grantable app id and returns
// the deduplicated slice in canonical order. An empty slice is valid.
func ValidateApps(apps []string) ([]string, error) {
	seen := make(map[string]bool, len(apps))
	for _, app := range apps {
		if !slices.Contains(grantableApps, app) {
			return nil, ErrInvalidApp
		}
		seen[app] = true
	}
	return orderedAppSet(seen), nil
}

func orderedAppSet(seen map[string]bool) []string {
	ordered := make([]string, 0, len(seen))
	for _, app := range grantableApps {
		if seen[app] {
			ordered = append(ordered, app)
		}
	}
	return ordered
}

func orderApps(apps []string) []string {
	seen := make(map[string]bool, len(apps))
	for _, app := range apps {
		seen[app] = true
	}
	return orderedAppSet(seen)
}

func resolveApps(apps *[]string) ([]string, error) {
	if apps == nil {
		return AllApps(), nil
	}
	return ValidateApps(*apps)
}

func replaceUserAppsTx(ctx context.Context, q db.Querier, userID int64, apps []string) error {
	if err := q.DeleteUserAppGrants(ctx, userID); err != nil {
		return fmt.Errorf("clear app grants: %w", err)
	}
	for _, app := range apps {
		if err := q.InsertUserAppGrant(ctx, db.InsertUserAppGrantParams{
			UserID: userID,
			AppID:  app,
		}); err != nil {
			return fmt.Errorf("grant app %q: %w", app, err)
		}
	}
	return nil
}

// HasAnyApp reports whether userID holds at least one grant in apps (#4115).
// An empty apps slice returns false without querying the database. Admins are
// not exempt: app grants apply uniformly to every account.
func HasAnyApp(ctx context.Context, queries db.Querier, userID int64, apps ...string) (bool, error) {
	if len(apps) == 0 {
		return false, nil
	}
	granted, err := queries.ListUserAppGrants(ctx, userID)
	if err != nil {
		return false, fmt.Errorf("list user app grants: %w", err)
	}
	for _, app := range granted {
		if slices.Contains(apps, app) {
			return true, nil
		}
	}
	return false, nil
}

// ListUserApps returns the grantable apps granted to userID in canonical order.
func ListUserApps(ctx context.Context, queries db.Querier, userID int64) ([]string, error) {
	rows, err := queries.ListUserAppGrants(ctx, userID)
	if err != nil {
		return nil, fmt.Errorf("list user app grants: %w", err)
	}
	return orderApps(rows), nil
}

// ListAllUserApps returns every account's granted apps keyed by user id in
// canonical order.
func ListAllUserApps(ctx context.Context, queries db.Querier) (map[int64][]string, error) {
	rows, err := queries.ListAllUserAppGrants(ctx)
	if err != nil {
		return nil, fmt.Errorf("list all app grants: %w", err)
	}
	byUser := make(map[int64]map[string]bool)
	for _, row := range rows {
		seen := byUser[row.UserID]
		if seen == nil {
			seen = make(map[string]bool)
			byUser[row.UserID] = seen
		}
		seen[row.AppID] = true
	}
	out := make(map[int64][]string, len(byUser))
	for userID, seen := range byUser {
		out[userID] = orderedAppSet(seen)
	}
	return out, nil
}

// SetUserAppsParams replaces Username's granted apps (#4116).
type SetUserAppsParams struct {
	Database *db.DatabaseSqlc
	Username string
	Apps     []string
}

// SetUserAppsResult names the updated account and its canonical granted apps.
type SetUserAppsResult struct {
	UserID int64
	Apps   []string
}

// SetUserApps replaces the named account's app grants without altering its
// admin role. Returns ErrInvalidApp on unknown app ids and ErrUserNotFound
// when no account has that username.
func SetUserApps(ctx context.Context, params SetUserAppsParams) (SetUserAppsResult, error) {
	ordered, err := ValidateApps(params.Apps)
	if err != nil {
		return SetUserAppsResult{}, err
	}
	if params.Database == nil {
		return SetUserAppsResult{}, errors.New("database not initialized")
	}

	var userID int64
	err = db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		user, err := q.GetUserByUsername(ctx, params.Username)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrUserNotFound
		}
		if err != nil {
			return fmt.Errorf("look up %q: %w", params.Username, err)
		}
		userID = user.ID
		return replaceUserAppsTx(ctx, q, user.ID, ordered)
	})
	if err != nil {
		return SetUserAppsResult{}, err
	}
	return SetUserAppsResult{UserID: userID, Apps: ordered}, nil
}
