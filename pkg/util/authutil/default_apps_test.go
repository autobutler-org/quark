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

// TestAllApps_PinnedForTheDefault holds the grantable apps to the nine every
// following account holds a copy of (#5132). With no default_apps row stored
// the default is AllApps(), so a new app would join the default while no
// follower holds it.
func TestAllApps_PinnedForTheDefault(t *testing.T) {
	pinned := []string{"files", "photos", "calendar", "docs", "sheets", "slides", "books", "chat", "vault"}
	if got := authutil.AllApps(); !slices.Equal(got, pinned) {
		t.Fatalf("AllApps() = %v, pinned %v. Adding a grantable app needs, in the same change: "+
			"a migration that, when no 'default_apps' settings row exists, grants the new app to every "+
			"account with apps_customized = FALSE that is not pending (the absent row means every app, "+
			"so followers must hold it too); db.AppsGrantedOnUpgrade and the SQLite move's backfill "+
			"updated to match; and this list. Customized accounts and a stored default stay as they are.",
			got, pinned)
	}
}
