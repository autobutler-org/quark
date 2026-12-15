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

// ErrLandingAppNotGranted refuses a landing app id the account is not granted (#4120).
var ErrLandingAppNotGranted error = serverutil.NewHttpError(http.StatusBadRequest, "landing app must be one of the account's granted apps")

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

// ValidateLandingApp checks that an optional landing app id is either empty
// (nil or "") or one of the grantable app ids present in grantedApps (#4120).
func ValidateLandingApp(landingApp *string, grantedApps []string) (*string, error) {
	if landingApp == nil || *landingApp == "" {
		return nil, nil
	}
	v := *landingApp
	if !slices.Contains(grantableApps, v) {
		return nil, ErrInvalidApp
	}
	if !slices.Contains(grantedApps, v) {
		return nil, ErrLandingAppNotGranted
	}
	return &v, nil
}

// LandingAppFromNull converts a nullable users.landing_app column to a *string,
// returning nil when NULL or empty.
func LandingAppFromNull(ns sql.NullString) *string {
	if !ns.Valid || ns.String == "" {
		return nil
	}
	v := ns.String
	return &v
}

func nullStringFromPtr(s *string) sql.NullString {
	if s == nil || *s == "" {
		return sql.NullString{}
	}
	return sql.NullString{String: *s, Valid: true}
}

func setUserLandingAppTx(ctx context.Context, q db.Querier, userID int64, landingApp *string) (*string, error) {
	if landingApp != nil && *landingApp != "" && !slices.Contains(grantableApps, *landingApp) {
		return nil, ErrInvalidApp
	}
	if _, err := q.GetUserByID(ctx, userID); errors.Is(err, sql.ErrNoRows) {
		return nil, ErrUserNotFound
	} else if err != nil {
		return nil, fmt.Errorf("look up user %d: %w", userID, err)
	}
	var normalized *string
	if landingApp != nil && *landingApp != "" {
		granted, err := ListUserApps(ctx, q, userID)
		if err != nil {
			return nil, err
		}
		normalized, err = ValidateLandingApp(landingApp, granted)
		if err != nil {
			return nil, err
		}
	}
	if err := q.SetUserLandingApp(ctx, db.SetUserLandingAppParams{
		ID:         userID,
		LandingApp: nullStringFromPtr(normalized),
	}); err != nil {
		return nil, fmt.Errorf("set landing app: %w", err)
	}
	return normalized, nil
}

// SetUserLandingAppParams updates a user's preferred landing app (#4120).
type SetUserLandingAppParams struct {
	Database   *db.DatabaseSqlc
	UserID     int64
	LandingApp *string
}

// SetUserLandingAppResult returns the saved landing app id (or nil when cleared).
type SetUserLandingAppResult struct {
	LandingApp *string
}

// SetUserLandingApp sets or clears a user's preferred landing app (#4120).
// Nil or empty string clears users.landing_app to NULL; non-empty values must
// name a grantable app currently granted to the account.
func SetUserLandingApp(ctx context.Context, params SetUserLandingAppParams) (SetUserLandingAppResult, error) {
	if params.LandingApp != nil && *params.LandingApp != "" && !slices.Contains(grantableApps, *params.LandingApp) {
		return SetUserLandingAppResult{}, ErrInvalidApp
	}
	if params.Database == nil {
		return SetUserLandingAppResult{}, errors.New("database not initialized")
	}
	var saved *string
	err := db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		var err error
		saved, err = setUserLandingAppTx(ctx, q, params.UserID, params.LandingApp)
		return err
	})
	if err != nil {
		return SetUserLandingAppResult{}, err
	}
	return SetUserLandingAppResult{LandingApp: saved}, nil
}

// SetUserAppsParams replaces Username's granted apps (#4116), and optionally
// updates its preferred landing app (#4120).
type SetUserAppsParams struct {
	Database      *db.DatabaseSqlc
	Username      string
	Apps          []string
	SetLandingApp bool
	LandingApp    *string
}

// SetUserAppsResult names the updated account, its canonical granted apps, and
// its stored landing app id.
type SetUserAppsResult struct {
	UserID     int64
	Apps       []string
	LandingApp *string
}

// SetUserApps replaces the named account's app grants without altering its
// admin role. When SetLandingApp is true, it validates LandingApp against the
// replacement Apps list and updates users.landing_app atomically; when false,
// users.landing_app is left untouched even if its app was revoked (#4120).
// Returns ErrInvalidApp on unknown app ids, ErrLandingAppNotGranted when an
// explicit landing app is absent from Apps, and ErrUserNotFound when no
// account has that username.
func SetUserApps(ctx context.Context, params SetUserAppsParams) (SetUserAppsResult, error) {
	ordered, err := ValidateApps(params.Apps)
	if err != nil {
		return SetUserAppsResult{}, err
	}
	var validatedLanding *string
	if params.SetLandingApp {
		validatedLanding, err = ValidateLandingApp(params.LandingApp, ordered)
		if err != nil {
			return SetUserAppsResult{}, err
		}
	}
	if params.Database == nil {
		return SetUserAppsResult{}, errors.New("database not initialized")
	}

	var userID int64
	var finalLanding *string
	err = db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		user, err := q.GetUserByUsername(ctx, params.Username)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrUserNotFound
		}
		if err != nil {
			return fmt.Errorf("look up %q: %w", params.Username, err)
		}
		userID = user.ID
		if err := replaceUserAppsTx(ctx, q, user.ID, ordered); err != nil {
			return err
		}
		if params.SetLandingApp {
			if err := q.SetUserLandingApp(ctx, db.SetUserLandingAppParams{
				ID:         user.ID,
				LandingApp: nullStringFromPtr(validatedLanding),
			}); err != nil {
				return fmt.Errorf("set landing app: %w", err)
			}
			finalLanding = validatedLanding
		} else {
			finalLanding = LandingAppFromNull(user.LandingApp)
		}
		return nil
	})
	if err != nil {
		return SetUserAppsResult{}, err
	}
	return SetUserAppsResult{UserID: userID, Apps: ordered, LandingApp: finalLanding}, nil
}
