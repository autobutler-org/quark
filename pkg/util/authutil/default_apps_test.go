package authutil_test

import (
	"context"
	"errors"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func appsOf(t *testing.T, database *db.DatabaseSqlc, username string) ([]string, bool) {
	t.Helper()
	ctx := context.Background()
	user, err := database.Queries.GetUserByUsername(ctx, username)
	if err != nil {
		t.Fatal(err)
	}
	apps, err := authutil.ListUserApps(ctx, database.Queries, user.ID)
	if err != nil {
		t.Fatal(err)
	}
	full, err := database.Queries.GetUserByID(ctx, user.ID)
	if err != nil {
		t.Fatal(err)
	}
	return apps, full.AppsCustomized
}

func TestDefaultApps_EveryAppUntilSet(t *testing.T) {
	database := newTestDB(t)
	got, err := authutil.DefaultApps(context.Background(), database.Queries)
	if err != nil || !slices.Equal(got, authutil.AllApps()) {
		t.Fatalf("DefaultApps = %v, %v; want every app", got, err)
	}
}

// TestSetDefaultApps_FollowersFollowAndCustomizedKeep covers #5132: changing
// the default changes what a following account can open and leaves a
// customized one alone, and a reset account follows again.
func TestSetDefaultApps_FollowersFollowAndCustomizedKeep(t *testing.T) {
	database := newTestDB(t)
	ctx := context.Background()
	mkStatusUser(t, database.Queries, "follower", authutil.StatusActive)
	mkStatusUser(t, database.Queries, "custom", authutil.StatusActive)
	if _, err := authutil.ResetUserApps(ctx, database, "follower"); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{Database: database, Username: "custom", Apps: []string{"chat", "files"}}); err != nil {
		t.Fatal(err)
	}

	saved, err := authutil.SetDefaultApps(ctx, database, []string{"chat", "photos", "chat"})
	if want := []string{"photos", "chat"}; err != nil || !slices.Equal(saved, want) {
		t.Fatalf("SetDefaultApps = %v, %v; want %v", saved, err, want)
	}
	if got, _ := authutil.DefaultApps(ctx, database.Queries); !slices.Equal(got, saved) {
		t.Errorf("DefaultApps = %v, want %v", got, saved)
	}
	if apps, customized := appsOf(t, database, "follower"); customized || !slices.Equal(apps, saved) {
		t.Errorf("follower = %v customized %v; want %v following", apps, customized, saved)
	}
	if apps, customized := appsOf(t, database, "custom"); !customized || !slices.Equal(apps, []string{"files", "chat"}) {
		t.Errorf("custom = %v customized %v; want [files chat] customized", apps, customized)
	}

	if _, err := authutil.SetDefaultApps(ctx, database, []string{"files", "bogus"}); !errors.Is(err, authutil.ErrInvalidApp) {
		t.Errorf("unknown app = %v, want ErrInvalidApp", err)
	}
	if got, _ := authutil.DefaultApps(ctx, database.Queries); !slices.Equal(got, saved) {
		t.Errorf("refused default changed it to %v", got)
	}

	reset, err := authutil.ResetUserApps(ctx, database, "custom")
	if err != nil || reset.AppsCustomized || !slices.Equal(reset.Apps, saved) {
		t.Fatalf("ResetUserApps = %+v, %v; want %v following", reset, err, saved)
	}
	if _, err := authutil.SetDefaultApps(ctx, database, []string{}); err != nil {
		t.Fatal(err)
	}
	for _, username := range []string{"follower", "custom"} {
		if apps, customized := appsOf(t, database, username); customized || len(apps) != 0 {
			t.Errorf("%s = %v customized %v; want no apps, following", username, apps, customized)
		}
	}
	if _, err := authutil.ResetUserApps(ctx, database, "nobody"); !errors.Is(err, authutil.ErrUserNotFound) {
		t.Errorf("reset unknown = %v, want ErrUserNotFound", err)
	}
}

// TestGetAuthStatus_DefaultTakesAwayLandingAndPins: an account whose landing
// and pinned apps leave the default it follows still reads its status (#5132).
func TestGetAuthStatus_DefaultTakesAwayLandingAndPins(t *testing.T) {
	database := newTestDB(t)
	ctx := context.Background()
	mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
	reset, err := authutil.ResetUserApps(ctx, database, "bob")
	if err != nil {
		t.Fatal(err)
	}
	photos := "photos"
	if _, err := authutil.SetUserAppPrefs(ctx, authutil.SetUserAppPrefsParams{
		Database: database, UserID: reset.UserID,
		SetLandingApp: true, LandingApp: &photos,
		SetPinnedApps: true, PinnedApps: []string{"photos", "files"},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.SetDefaultApps(ctx, database, []string{"files"}); err != nil {
		t.Fatal(err)
	}
	login, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{Username: "bob", AuthKey: statusKey})
	if err != nil {
		t.Fatal(err)
	}
	status, err := authutil.GetAuthStatus(ctx, database.Queries, authutil.GetAuthStatusParams{SessionToken: login.SessionToken})
	if err != nil {
		t.Fatal(err)
	}
	// The landing app stays, so it returns with photos, and the client falls
	// back to the first app held (#4120); the pin on photos is left out.
	if !slices.Equal(status.Apps, []string{"files"}) || status.AppsCustomized ||
		status.LandingApp == nil || *status.LandingApp != photos || !slices.Equal(status.PinnedApps, []string{"files"}) {
		t.Errorf("status = apps %v customized %v landing %v pinned %v; want [files] false photos [files]",
			status.Apps, status.AppsCustomized, status.LandingApp, status.PinnedApps)
	}
}

// TestSetDefaultApps_SkipsPendingRequests: a pending request holds no grant
// (#5132); approving it gives it the default.
func TestSetDefaultApps_SkipsPendingRequests(t *testing.T) {
	database := newTestDB(t)
	ctx := context.Background()
	mkStatusUser(t, database.Queries, "asker", authutil.StatusPending)
	if _, err := authutil.SetDefaultApps(ctx, database, []string{"files", "chat"}); err != nil {
		t.Fatal(err)
	}
	if apps, _ := appsOf(t, database, "asker"); len(apps) != 0 {
		t.Errorf("pending asker holds %v, want no grant", apps)
	}
	if _, err := authutil.ApproveRequest(ctx, authutil.ApproveRequestParams{Database: database, Username: "asker", Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	if apps, customized := appsOf(t, database, "asker"); customized || !slices.Equal(apps, []string{"files", "chat"}) {
		t.Errorf("approved asker = %v customized %v; want [files chat] following", apps, customized)
	}
	if _, err := authutil.SetDefaultApps(ctx, database, []string{"photos"}); err != nil {
		t.Fatal(err)
	}
	if apps, _ := appsOf(t, database, "asker"); !slices.Equal(apps, []string{"photos"}) {
		t.Errorf("approved asker = %v after a default change, want [photos]", apps)
	}
}

// TestAllApps_PinnedForTheDefault holds the grantable apps to those every
// following account holds a copy of (#5132). With no default_apps row stored
// the default is AllApps(), so a new app would join the default while no
// follower holds it.
func TestAllApps_PinnedForTheDefault(t *testing.T) {
	pinned := []string{"files", "photos", "music", "videos", "calendar", "docs", "sheets", "slides", "books", "chat", "vault", "feeds"}
	if got := authutil.AllApps(); !slices.Equal(got, pinned) {
		t.Fatalf("AllApps() = %v, pinned %v. Adding a grantable app needs, in the same change: "+
			"a migration that, when no 'default_apps' settings row exists, grants the new app to every "+
			"account with apps_customized = FALSE that is not pending (the absent row means every app, "+
			"so followers must hold it too); db.AppsGrantedOnUpgrade and the SQLite move's backfill "+
			"updated to match; and this list. Customized accounts and a stored default stay as they are.",
			got, pinned)
	}
}

// grantRaw gives username exactly apps the way the previous release writes
// them: no apps lock, and users.apps_customized left as it is (#5162).
func grantRaw(t *testing.T, database *db.DatabaseSqlc, username string, apps ...string) {
	t.Helper()
	ctx := context.Background()
	user, err := database.Queries.GetUserByUsername(ctx, username)
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.DeleteUserAppGrants(ctx, user.ID); err != nil {
		t.Fatal(err)
	}
	for _, app := range apps {
		if err := database.Queries.InsertUserAppGrant(ctx, db.InsertUserAppGrantParams{UserID: user.ID, AppID: app}); err != nil {
			t.Fatal(err)
		}
	}
}

// TestSetDefaultApps_KeepsAppsTheOldReleaseChanged covers #5162: during a
// rolling upgrade the previous release changes a follower's apps without
// marking it customized. A default change keeps those apps and marks the
// account customized; a follower still holding the old default moves on.
func TestSetDefaultApps_KeepsAppsTheOldReleaseChanged(t *testing.T) {
	database := newTestDB(t)
	ctx := context.Background()
	for _, name := range []string{"same", "changed", "emptied", "later"} {
		mkStatusUser(t, database.Queries, name, authutil.StatusActive)
		if _, err := authutil.ResetUserApps(ctx, database, name); err != nil {
			t.Fatal(err)
		}
	}
	grantRaw(t, database, "changed", "chat")
	grantRaw(t, database, "emptied")

	// The first change: no default stored, so the old default is every app.
	if _, err := authutil.SetDefaultApps(ctx, database, []string{"files", "photos"}); err != nil {
		t.Fatal(err)
	}
	for name, want := range map[string]struct {
		apps       []string
		customized bool
	}{
		"same":    {[]string{"files", "photos"}, false},
		"later":   {[]string{"files", "photos"}, false},
		"changed": {[]string{"chat"}, true},
		"emptied": {[]string{}, true},
	} {
		if apps, customized := appsOf(t, database, name); customized != want.customized || !slices.Equal(apps, want.apps) {
			t.Errorf("after the first change %s = %v customized %v; want %v customized %v", name, apps, customized, want.apps, want.customized)
		}
	}

	// A later change compares against the stored default.
	grantRaw(t, database, "later", "files")
	if _, err := authutil.SetDefaultApps(ctx, database, []string{"docs"}); err != nil {
		t.Fatal(err)
	}
	if apps, customized := appsOf(t, database, "same"); customized || !slices.Equal(apps, []string{"docs"}) {
		t.Errorf("same = %v customized %v; want [docs] following", apps, customized)
	}
	if apps, customized := appsOf(t, database, "later"); !customized || !slices.Equal(apps, []string{"files"}) {
		t.Errorf("later = %v customized %v; want [files] customized", apps, customized)
	}
}

// TestResetUserApps_PendingRequestHoldsNoGrant covers #5163: a reset pending
// request follows the default but holds no grant until it is approved.
func TestResetUserApps_PendingRequestHoldsNoGrant(t *testing.T) {
	database := newTestDB(t)
	ctx := context.Background()
	mkStatusUser(t, database.Queries, "asker", authutil.StatusPending)
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{Database: database, Username: "asker", Apps: []string{"chat"}}); err != nil {
		t.Fatal(err)
	}
	reset, err := authutil.ResetUserApps(ctx, database, "asker")
	if err != nil {
		t.Fatal(err)
	}
	if len(reset.Apps) != 0 || reset.AppsCustomized {
		t.Errorf("ResetUserApps = %v customized %v; want no app, following", reset.Apps, reset.AppsCustomized)
	}
	if apps, customized := appsOf(t, database, "asker"); customized || len(apps) != 0 {
		t.Errorf("pending asker = %v customized %v; want no grant, following", apps, customized)
	}
	if _, err := authutil.ApproveRequest(ctx, authutil.ApproveRequestParams{Database: database, Username: "asker", Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	if apps, customized := appsOf(t, database, "asker"); customized || !slices.Equal(apps, authutil.AllApps()) {
		t.Errorf("approved asker = %v customized %v; want every app, following", apps, customized)
	}
}
