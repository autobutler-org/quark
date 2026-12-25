package authutil

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Stable ids for every everyday drawer app (#4113, #4115, #4116, #5325).
const (
	AppFiles    = "files"
	AppPhotos   = "photos"
	AppMusic    = "music"
	AppVideos   = "videos"
	AppCalendar = "calendar"
	AppDocs     = "docs"
	AppSheets   = "sheets"
	AppSlides   = "slides"
	AppBooks    = "books"
	AppChat     = "chat"
	AppVault    = "vault"
	AppFeeds    = "feeds"
)

// grantableApps lists every everyday drawer app id in canonical order
// (#4113, #4116). Feeds comes last because an account without a landing app
// opens on the first of these it holds, and accounts gained Feeds after the
// others (#5325).
var grantableApps = []string{
	AppFiles,
	AppPhotos,
	AppMusic,
	AppVideos,
	AppCalendar,
	AppDocs,
	AppSheets,
	AppSlides,
	AppBooks,
	AppChat,
	AppVault,
	AppFeeds,
}

// ErrInvalidApp refuses an unknown grantable app id (#4116).
var ErrInvalidApp error = serverutil.NewHttpError(http.StatusBadRequest, "unknown app id")

// ErrLandingAppNotGranted refuses a landing app id the account is not granted (#4120).
var ErrLandingAppNotGranted error = serverutil.NewHttpError(http.StatusBadRequest, "landing app must be one of the account's granted apps")

// ErrPinnedAppNotGranted refuses a pinned app id the account is not granted (#4662).
var ErrPinnedAppNotGranted error = serverutil.NewHttpError(http.StatusBadRequest, "pinned apps must be among the account's granted apps")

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

// DefaultApps returns the Quark-wide default apps in canonical order: what
// every account that is not customized can open (#5132). Every app until an
// admin sets them.
func DefaultApps(ctx context.Context, q db.Querier) ([]string, error) {
	raw, err := q.GetSetting(ctx, db.DefaultAppsSettingKey)
	if errors.Is(err, sql.ErrNoRows) {
		return AllApps(), nil
	}
	if err != nil {
		return nil, fmt.Errorf("read default apps: %w", err)
	}
	var apps []string
	if err := json.Unmarshal([]byte(raw), &apps); err != nil {
		return nil, fmt.Errorf("parse default apps: %w", err)
	}
	return orderApps(apps), nil
}

// SetDefaultApps stores the Quark-wide default apps and grants exactly them
// to every account that follows the default, in one transaction (#5132).
// Customized accounts keep their own apps, and so does a follower whose apps
// differ from the current default, which the previous release changed during
// a rolling upgrade: it becomes customized (#5162). It returns the saved set in
// canonical order, or ErrInvalidApp on an unknown id.
//
// Landing and pinned apps are left as they are: a reader drops one the
// account can no longer open.
func SetDefaultApps(ctx context.Context, database *db.DatabaseSqlc, apps []string) ([]string, error) {
	ordered, err := ValidateApps(apps)
	if err != nil {
		return nil, err
	}
	if database == nil {
		return nil, errors.New("database not initialized")
	}
	encoded := db.MarshalStringList(ordered)
	err = db.InTx(ctx, database.Db, func(q db.Querier) error {
		if err := q.LockAppGrants(ctx); err != nil {
			return fmt.Errorf("lock app grants: %w", err)
		}
		current, err := DefaultApps(ctx, q)
		if err != nil {
			return err
		}
		if err := q.CustomizeDivergedFollowers(ctx, db.MarshalStringList(current)); err != nil {
			return fmt.Errorf("keep apps changed by the previous release: %w", err)
		}
		if err := q.SetSetting(ctx, db.SetSettingParams{Key: db.DefaultAppsSettingKey, Value: encoded}); err != nil {
			return fmt.Errorf("save default apps: %w", err)
		}
		if err := q.DeleteDefaultAppGrants(ctx); err != nil {
			return fmt.Errorf("clear default app grants: %w", err)
		}
		if err := q.GrantDefaultApps(ctx, encoded); err != nil {
			return fmt.Errorf("grant default apps: %w", err)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return ordered, nil
}

// resolveApps returns the apps a new account starts with, and its validated
// landing and pinned apps: apps when the admin chose them, which customizes
// the account, or the default apps when apps is nil, which the account then
// follows (#5132). Run it under LockAppGrants, so the default it reads cannot
// change before the account commits.
func resolveApps(ctx context.Context, q db.Querier, apps *[]string, landing *string, pinned []string) (resolved []string, customized bool, landingApp *string, pinnedApps []string, err error) {
	if apps == nil {
		resolved, err = DefaultApps(ctx, q)
	} else {
		resolved, err = ValidateApps(*apps)
	}
	if err != nil {
		return nil, false, nil, nil, err
	}
	if landingApp, err = ValidateLandingApp(landing, resolved); err != nil {
		return nil, false, nil, nil, err
	}
	if pinnedApps, err = ValidatePinnedApps(pinned, resolved); err != nil {
		return nil, false, nil, nil, err
	}
	return resolved, apps != nil, landingApp, pinnedApps, nil
}

// replaceUserAppsTx gives userID exactly apps, and records whether they are
// its own (customized) or the default it follows (#5132). Every account's
// grants are stored either way, so readers never need the default.
func replaceUserAppsTx(ctx context.Context, q db.Querier, userID int64, apps []string, customized bool) error {
	if err := q.SetUserAppsCustomized(ctx, db.SetUserAppsCustomizedParams{ID: userID, AppsCustomized: customized}); err != nil {
		return fmt.Errorf("mark app grants customized: %w", err)
	}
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
	granted, err := ListUserApps(ctx, queries, userID)
	if err != nil {
		return false, err
	}
	for _, app := range granted {
		if slices.Contains(apps, app) {
			return true, nil
		}
	}
	return false, nil
}

// ListUserApps returns the grantable apps userID can open in canonical order:
// its effective apps, which every per-account reader goes through
// (ListAllUserApps is the bulk form for the accounts list). They are stored
// for every account, the default copied in for one that follows it, so
// reading them never needs the default (#5132).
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

// ValidatePinnedApps checks that every id in pinnedApps is a known grantable app
// id granted in grantedApps (#4662), returning a non-nil deduplicated slice in
// caller pin order.
func ValidatePinnedApps(pinnedApps, grantedApps []string) ([]string, error) {
	ordered := make([]string, 0, len(pinnedApps))
	seen := make(map[string]bool, len(pinnedApps))
	for _, app := range pinnedApps {
		if !slices.Contains(grantableApps, app) {
			return nil, ErrInvalidApp
		}
		if !slices.Contains(grantedApps, app) {
			return nil, ErrPinnedAppNotGranted
		}
		if seen[app] {
			continue
		}
		seen[app] = true
		ordered = append(ordered, app)
	}
	return ordered, nil
}

// MarshalPinnedApps serializes an ordered pinned-app slice for users.pinned_apps,
// always encoding an empty/nil slice as "[]".
func MarshalPinnedApps(pinnedApps []string) (string, error) {
	if pinnedApps == nil {
		pinnedApps = []string{}
	}
	raw, err := json.Marshal(pinnedApps)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// ParsePinnedApps decodes users.pinned_apps into known grantable app ids,
// preserving pin order and deduplicating. Empty or unreadable values return a
// non-nil empty slice.
func ParsePinnedApps(raw string) []string {
	if raw == "" {
		return []string{}
	}
	var parsed []string
	if err := json.Unmarshal([]byte(raw), &parsed); err != nil {
		return []string{}
	}
	return filterKnownApps(parsed)
}

// FilterPinnedApps returns the grantable apps in pinnedApps that are also in
// grantedApps, preserving pin order and deduplicating (#4662).
func FilterPinnedApps(pinnedApps, grantedApps []string) []string {
	out := make([]string, 0, len(pinnedApps))
	seen := make(map[string]bool, len(pinnedApps))
	for _, app := range pinnedApps {
		if seen[app] || !slices.Contains(grantableApps, app) || !slices.Contains(grantedApps, app) {
			continue
		}
		seen[app] = true
		out = append(out, app)
	}
	return out
}

func filterKnownApps(apps []string) []string {
	out := make([]string, 0, len(apps))
	seen := make(map[string]bool, len(apps))
	for _, app := range apps {
		if seen[app] || !slices.Contains(grantableApps, app) {
			continue
		}
		seen[app] = true
		out = append(out, app)
	}
	return out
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

// SetUserAppPrefsParams updates a user's landing app (#4120) and/or ordered
// pinned drawer apps (#4662).
type SetUserAppPrefsParams struct {
	Database      *db.DatabaseSqlc
	UserID        int64
	SetLandingApp bool
	LandingApp    *string
	SetPinnedApps bool
	PinnedApps    []string
}

// SetUserAppPrefsResult returns the saved landing app id and effective granted
// pinned app ids in pin order.
type SetUserAppPrefsResult struct {
	LandingApp *string
	PinnedApps []string
}

func writeUserAppPrefsTx(
	ctx context.Context,
	q db.Querier,
	userID int64,
	writeLanding bool,
	landingApp *string,
	writePinned bool,
	pinnedApps []string,
) error {
	if writeLanding {
		if err := q.SetUserLandingApp(ctx, db.SetUserLandingAppParams{
			ID:         userID,
			LandingApp: nullStringFromPtr(landingApp),
		}); err != nil {
			return fmt.Errorf("set landing app: %w", err)
		}
	}
	if writePinned {
		marshaled, err := MarshalPinnedApps(pinnedApps)
		if err != nil {
			return fmt.Errorf("marshal pinned apps: %w", err)
		}
		if err := q.SetUserPinnedApps(ctx, db.SetUserPinnedAppsParams{
			ID:         userID,
			PinnedApps: marshaled,
		}); err != nil {
			return fmt.Errorf("set pinned apps: %w", err)
		}
	}
	return nil
}

func setUserAppPrefsTx(
	ctx context.Context,
	q db.Querier,
	userID int64,
	setLandingApp bool,
	landingApp *string,
	setPinnedApps bool,
	pinnedApps []string,
) (SetUserAppPrefsResult, error) {
	if setLandingApp && landingApp != nil && *landingApp != "" && !slices.Contains(grantableApps, *landingApp) {
		return SetUserAppPrefsResult{}, ErrInvalidApp
	}
	if setPinnedApps {
		for _, app := range pinnedApps {
			if !slices.Contains(grantableApps, app) {
				return SetUserAppPrefsResult{}, ErrInvalidApp
			}
		}
	}
	user, err := q.GetUserByID(ctx, userID)
	if errors.Is(err, sql.ErrNoRows) {
		return SetUserAppPrefsResult{}, ErrUserNotFound
	} else if err != nil {
		return SetUserAppPrefsResult{}, fmt.Errorf("look up user %d: %w", userID, err)
	}

	storedPins := ParsePinnedApps(user.PinnedApps)
	needGrants := (setLandingApp && landingApp != nil && *landingApp != "") ||
		(setPinnedApps && len(pinnedApps) > 0) ||
		(!setPinnedApps && len(storedPins) > 0)
	var granted []string
	if needGrants {
		granted, err = ListUserApps(ctx, q, userID)
		if err != nil {
			return SetUserAppPrefsResult{}, err
		}
	}

	var finalLanding *string
	if setLandingApp {
		if landingApp != nil && *landingApp != "" {
			finalLanding, err = ValidateLandingApp(landingApp, granted)
			if err != nil {
				return SetUserAppPrefsResult{}, err
			}
		}
	} else {
		finalLanding = LandingAppFromNull(user.LandingApp)
	}

	var finalPinned []string
	if setPinnedApps {
		if len(pinnedApps) > 0 {
			finalPinned, err = ValidatePinnedApps(pinnedApps, granted)
			if err != nil {
				return SetUserAppPrefsResult{}, err
			}
		} else {
			finalPinned = []string{}
		}
	} else if len(storedPins) > 0 {
		finalPinned = FilterPinnedApps(storedPins, granted)
	} else {
		finalPinned = []string{}
	}

	if err := writeUserAppPrefsTx(ctx, q, userID, setLandingApp, finalLanding, setPinnedApps, finalPinned); err != nil {
		return SetUserAppPrefsResult{}, err
	}

	return SetUserAppPrefsResult{
		LandingApp: finalLanding,
		PinnedApps: finalPinned,
	}, nil
}

func setUserLandingAppTx(ctx context.Context, q db.Querier, userID int64, landingApp *string) (*string, error) {
	res, err := setUserAppPrefsTx(ctx, q, userID, true, landingApp, false, nil)
	if err != nil {
		return nil, err
	}
	return res.LandingApp, nil
}

// SetUserAppPrefs updates a user's preferred landing app and/or ordered pinned
// drawer apps (#4120, #4662).
func SetUserAppPrefs(ctx context.Context, params SetUserAppPrefsParams) (SetUserAppPrefsResult, error) {
	if params.SetLandingApp && params.LandingApp != nil && *params.LandingApp != "" && !slices.Contains(grantableApps, *params.LandingApp) {
		return SetUserAppPrefsResult{}, ErrInvalidApp
	}
	if params.SetPinnedApps {
		for _, app := range params.PinnedApps {
			if !slices.Contains(grantableApps, app) {
				return SetUserAppPrefsResult{}, ErrInvalidApp
			}
		}
	}
	if params.Database == nil {
		return SetUserAppPrefsResult{}, errors.New("database not initialized")
	}
	var saved SetUserAppPrefsResult
	err := db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		var err error
		saved, err = setUserAppPrefsTx(
			ctx,
			q,
			params.UserID,
			params.SetLandingApp,
			params.LandingApp,
			params.SetPinnedApps,
			params.PinnedApps,
		)
		return err
	})
	if err != nil {
		return SetUserAppPrefsResult{}, err
	}
	return saved, nil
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
	res, err := SetUserAppPrefs(ctx, SetUserAppPrefsParams{
		Database:      params.Database,
		UserID:        params.UserID,
		SetLandingApp: true,
		LandingApp:    params.LandingApp,
	})
	if err != nil {
		return SetUserLandingAppResult{}, err
	}
	return SetUserLandingAppResult{LandingApp: res.LandingApp}, nil
}

// SetUserAppsParams replaces Username's granted apps (#4116), and optionally
// updates its preferred landing app (#4120) and pinned drawer apps (#4662).
type SetUserAppsParams struct {
	Database *db.DatabaseSqlc
	Username string
	Apps     []string
	// KeepApps ignores Apps and leaves the account's apps, and whether it
	// follows the default apps, as they are: only the landing and pinned
	// apps change, validated against what it can open now (#5132).
	KeepApps      bool
	SetLandingApp bool
	LandingApp    *string
	SetPinnedApps bool
	PinnedApps    []string
}

// SetUserAppsResult names the updated account, its canonical granted apps, its
// stored landing app id, and its stored pinned app ids.
type SetUserAppsResult struct {
	UserID int64
	Apps   []string
	// AppsCustomized is true after SetUserApps and false after ResetUserApps
	// (#5132).
	AppsCustomized bool
	LandingApp     *string
	PinnedApps     []string
}

// SetUserApps replaces the named account's app grants without altering its
// admin role, which customizes the account: it stops following the default
// apps (#5132). When SetLandingApp / SetPinnedApps is true, it validates against
// the replacement Apps list and updates users.landing_app / users.pinned_apps
// atomically; when false, those columns are left untouched even if an app was
// revoked (#4120, #4662). Returns ErrInvalidApp on unknown app ids,
// ErrLandingAppNotGranted / ErrPinnedAppNotGranted when an explicit preference
// is absent from Apps, and ErrUserNotFound when no account has that username.
func SetUserApps(ctx context.Context, params SetUserAppsParams) (SetUserAppsResult, error) {
	if params.KeepApps {
		return setKeptUserAppPrefs(ctx, params)
	}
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
	var validatedPinned []string
	if params.SetPinnedApps {
		validatedPinned, err = ValidatePinnedApps(params.PinnedApps, ordered)
		if err != nil {
			return SetUserAppsResult{}, err
		}
	}
	if params.Database == nil {
		return SetUserAppsResult{}, errors.New("database not initialized")
	}

	var userID int64
	var finalLanding *string
	var finalPinned []string
	err = db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		if err := q.LockAppGrants(ctx); err != nil {
			return fmt.Errorf("lock app grants: %w", err)
		}
		user, err := q.GetUserByUsername(ctx, params.Username)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrUserNotFound
		}
		if err != nil {
			return fmt.Errorf("look up %q: %w", params.Username, err)
		}
		userID = user.ID
		if err := replaceUserAppsTx(ctx, q, user.ID, ordered, true); err != nil {
			return err
		}
		if params.SetLandingApp {
			finalLanding = validatedLanding
		} else {
			finalLanding = LandingAppFromNull(user.LandingApp)
		}
		if params.SetPinnedApps {
			finalPinned = validatedPinned
		} else {
			finalPinned = ParsePinnedApps(user.PinnedApps)
		}
		return writeUserAppPrefsTx(ctx, q, user.ID, params.SetLandingApp, validatedLanding, params.SetPinnedApps, validatedPinned)
	})
	if err != nil {
		return SetUserAppsResult{}, err
	}
	return SetUserAppsResult{
		UserID:         userID,
		Apps:           ordered,
		AppsCustomized: true,
		LandingApp:     finalLanding,
		PinnedApps:     finalPinned,
	}, nil
}

// setKeptUserAppPrefs is SetUserApps with KeepApps: it changes only the
// named account's landing and pinned apps (#5132).
func setKeptUserAppPrefs(ctx context.Context, params SetUserAppsParams) (SetUserAppsResult, error) {
	if params.Database == nil {
		return SetUserAppsResult{}, errors.New("database not initialized")
	}
	var result SetUserAppsResult
	err := db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		// Under the lock, a default change cannot take away an app between
		// the check against the account's apps and the write.
		if err := q.LockAppGrants(ctx); err != nil {
			return fmt.Errorf("lock app grants: %w", err)
		}
		user, err := q.GetUserByUsername(ctx, params.Username)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrUserNotFound
		}
		if err != nil {
			return fmt.Errorf("look up %q: %w", params.Username, err)
		}
		prefs, err := setUserAppPrefsTx(ctx, q, user.ID, params.SetLandingApp, params.LandingApp, params.SetPinnedApps, params.PinnedApps)
		if err != nil {
			return err
		}
		apps, err := ListUserApps(ctx, q, user.ID)
		if err != nil {
			return err
		}
		result = SetUserAppsResult{UserID: user.ID, Apps: apps, AppsCustomized: user.AppsCustomized,
			LandingApp: prefs.LandingApp, PinnedApps: prefs.PinnedApps}
		return nil
	})
	if err != nil {
		return SetUserAppsResult{}, err
	}
	return result, nil
}

// ResetUserApps has the named account follow the default apps again (#5132):
// it gets exactly the default now, and every later change to it. Its landing
// and pinned apps are kept; the returned pinned apps leave out what it can no
// longer open, as GET /auth/status does. A pending request is granted nothing
// until approval gives it the default (#5163). Returns ErrUserNotFound when no
// account has that username.
func ResetUserApps(ctx context.Context, database *db.DatabaseSqlc, username string) (SetUserAppsResult, error) {
	if database == nil {
		return SetUserAppsResult{}, errors.New("database not initialized")
	}
	var result SetUserAppsResult
	err := db.InTx(ctx, database.Db, func(q db.Querier) error {
		if err := q.LockAppGrants(ctx); err != nil {
			return fmt.Errorf("lock app grants: %w", err)
		}
		user, err := q.GetUserByUsername(ctx, username)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrUserNotFound
		}
		if err != nil {
			return fmt.Errorf("look up %q: %w", username, err)
		}
		apps := []string{}
		if user.Status != StatusPending {
			if apps, err = DefaultApps(ctx, q); err != nil {
				return err
			}
		}
		result = SetUserAppsResult{
			UserID:     user.ID,
			Apps:       apps,
			PinnedApps: FilterPinnedApps(ParsePinnedApps(user.PinnedApps), apps),
		}
		result.LandingApp = LandingAppFromNull(user.LandingApp)
		return replaceUserAppsTx(ctx, q, user.ID, apps, false)
	})
	if err != nil {
		return SetUserAppsResult{}, err
	}
	return result, nil
}
