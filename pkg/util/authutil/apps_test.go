package authutil_test

import (
	"context"
	"errors"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// TestAllApps_MatchesTheAppsGrantedOnUpgrade holds the list the SQLite move
// grants copied accounts to the grantable apps (#5122).
func TestAllApps_MatchesTheAppsGrantedOnUpgrade(t *testing.T) {
	t.Parallel()
	if got := authutil.AllApps(); !slices.Equal(got, db.AppsGrantedOnUpgrade) {
		t.Fatalf("AllApps() = %v, db.AppsGrantedOnUpgrade = %v; a new app needs both, and a migration granting it", got, db.AppsGrantedOnUpgrade)
	}
}

func TestAllApps(t *testing.T) {
	t.Parallel()
	want := []string{"files", "photos", "music", "videos", "calendar", "docs", "sheets", "slides", "books", "chat", "vault", "feeds"}
	got := authutil.AllApps()
	if !slices.Equal(got, want) {
		t.Fatalf("AllApps() = %v, want %v", got, want)
	}
	// Mutating the returned slice must not alter future calls.
	got[0] = "tampered"
	if again := authutil.AllApps(); !slices.Equal(again, want) {
		t.Errorf("AllApps() mutated to %v, want %v", again, want)
	}
}

func TestValidateApps(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name    string
		in      []string
		want    []string
		wantErr error
	}{
		{name: "empty slice", in: []string{}, want: []string{}},
		{name: "nil slice", in: nil, want: []string{}},
		{name: "deduplicates and canonicalizes order", in: []string{"vault", "chat", "files", "chat"}, want: []string{"files", "chat", "vault"}},
		{name: "all valid ids", in: []string{"feeds", "books", "slides", "sheets", "docs", "calendar", "videos", "music", "photos", "files", "vault", "chat"}, want: authutil.AllApps()},
		{name: "unknown id", in: []string{"files", "radio"}, wantErr: authutil.ErrInvalidApp},
		{name: "empty string id", in: []string{""}, wantErr: authutil.ErrInvalidApp},
		{name: "case mismatch", in: []string{"Files"}, wantErr: authutil.ErrInvalidApp},
		{name: "non-grantable settings id", in: []string{"settings"}, wantErr: authutil.ErrInvalidApp},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := authutil.ValidateApps(tc.in)
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("ValidateApps(%v) err = %v, want %v", tc.in, err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("ValidateApps(%v) unexpected err: %v", tc.in, err)
			}
			if got == nil {
				t.Fatalf("ValidateApps(%v) returned nil slice, want non-nil", tc.in)
			}
			if !slices.Equal(got, tc.want) {
				t.Errorf("ValidateApps(%v) = %v, want %v", tc.in, got, tc.want)
			}
		})
	}
}

type stubAppGrantQuerier struct {
	db.Querier
	apps   []string
	err    error
	called bool
}

func (s *stubAppGrantQuerier) ListUserAppGrants(_ context.Context, _ int64) ([]string, error) {
	s.called = true
	return s.apps, s.err
}

func TestHasAnyApp(t *testing.T) {
	t.Parallel()
	dbErr := errors.New("connection lost")
	cases := []struct {
		name       string
		granted    []string
		err        error
		required   []string
		want       bool
		wantErr    error
		wantCalled bool
	}{
		{
			name:       "matches single required app",
			granted:    []string{authutil.AppFiles, authutil.AppPhotos},
			required:   []string{authutil.AppFiles},
			want:       true,
			wantCalled: true,
		},
		{
			name:       "matches one of multiple required apps",
			granted:    []string{authutil.AppPhotos},
			required:   []string{authutil.AppFiles, authutil.AppPhotos},
			want:       true,
			wantCalled: true,
		},
		{
			name:       "lacks required app",
			granted:    []string{authutil.AppChat},
			required:   []string{authutil.AppFiles, authutil.AppPhotos},
			want:       false,
			wantCalled: true,
		},
		{
			name:       "empty granted set",
			granted:    []string{},
			required:   []string{authutil.AppVault},
			want:       false,
			wantCalled: true,
		},
		{
			name:       "empty required slice skips db",
			granted:    []string{authutil.AppFiles},
			required:   nil,
			want:       false,
			wantCalled: false,
		},
		{
			name:       "propagates db error",
			err:        dbErr,
			required:   []string{authutil.AppFiles},
			wantErr:    dbErr,
			wantCalled: true,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			stub := &stubAppGrantQuerier{apps: tc.granted, err: tc.err}
			got, err := authutil.HasAnyApp(context.Background(), stub, 42, tc.required...)
			if stub.called != tc.wantCalled {
				t.Fatalf("ListUserAppGrants called = %v, want %v", stub.called, tc.wantCalled)
			}
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("HasAnyApp err = %v, want %v", err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("HasAnyApp unexpected err: %v", err)
			}
			if got != tc.want {
				t.Errorf("HasAnyApp = %v, want %v", got, tc.want)
			}
		})
	}
}

func TestValidateLandingApp(t *testing.T) {
	t.Parallel()
	strPtr := func(s string) *string { return &s }
	cases := []struct {
		name    string
		in      *string
		granted []string
		want    *string
		wantErr error
	}{
		{name: "nil clears", in: nil, granted: []string{}, want: nil},
		{name: "empty string clears", in: strPtr(""), granted: []string{}, want: nil},
		{name: "granted app succeeds", in: strPtr(authutil.AppChat), granted: []string{authutil.AppFiles, authutil.AppChat}, want: strPtr(authutil.AppChat)},
		{name: "known but not granted returns ErrLandingAppNotGranted", in: strPtr(authutil.AppPhotos), granted: []string{authutil.AppFiles, authutil.AppChat}, wantErr: authutil.ErrLandingAppNotGranted},
		{name: "known with empty grants returns ErrLandingAppNotGranted", in: strPtr(authutil.AppFiles), granted: []string{}, wantErr: authutil.ErrLandingAppNotGranted},
		{name: "unknown app returns ErrInvalidApp", in: strPtr("radio"), granted: authutil.AllApps(), wantErr: authutil.ErrInvalidApp},
		{name: "case mismatch returns ErrInvalidApp", in: strPtr("Files"), granted: authutil.AllApps(), wantErr: authutil.ErrInvalidApp},
		{name: "non-grantable settings returns ErrInvalidApp", in: strPtr("settings"), granted: authutil.AllApps(), wantErr: authutil.ErrInvalidApp},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := authutil.ValidateLandingApp(tc.in, tc.granted)
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("ValidateLandingApp(%v, %v) err = %v, want %v", tc.in, tc.granted, err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("ValidateLandingApp unexpected err: %v", err)
			}
			if tc.want == nil {
				if got != nil {
					t.Fatalf("ValidateLandingApp = %q, want nil", *got)
				}
				return
			}
			if got == nil || *got != *tc.want {
				t.Fatalf("ValidateLandingApp = %v, want %q", got, *tc.want)
			}
		})
	}
}

func TestValidatePinnedApps(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name    string
		in      []string
		granted []string
		want    []string
		wantErr error
	}{
		{name: "nil slice", in: nil, granted: []string{}, want: []string{}},
		{name: "empty slice", in: []string{}, granted: []string{}, want: []string{}},
		{
			name:    "preserves order and deduplicates first occurrence",
			in:      []string{authutil.AppVault, authutil.AppChat, authutil.AppFiles, authutil.AppChat},
			granted: authutil.AllApps(),
			want:    []string{authutil.AppVault, authutil.AppChat, authutil.AppFiles},
		},
		{
			name:    "unknown app returns ErrInvalidApp",
			in:      []string{authutil.AppFiles, "radio"},
			granted: authutil.AllApps(),
			wantErr: authutil.ErrInvalidApp,
		},
		{
			name:    "non-grantable settings returns ErrInvalidApp",
			in:      []string{"settings"},
			granted: authutil.AllApps(),
			wantErr: authutil.ErrInvalidApp,
		},
		{
			name:    "case mismatch returns ErrInvalidApp",
			in:      []string{"Files"},
			granted: authutil.AllApps(),
			wantErr: authutil.ErrInvalidApp,
		},
		{
			name:    "empty string id returns ErrInvalidApp",
			in:      []string{""},
			granted: authutil.AllApps(),
			wantErr: authutil.ErrInvalidApp,
		},
		{
			name:    "ungranted app returns ErrPinnedAppNotGranted",
			in:      []string{authutil.AppFiles, authutil.AppPhotos},
			granted: []string{authutil.AppFiles},
			wantErr: authutil.ErrPinnedAppNotGranted,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := authutil.ValidatePinnedApps(tc.in, tc.granted)
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("ValidatePinnedApps(%v, %v) err = %v, want %v", tc.in, tc.granted, err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("ValidatePinnedApps unexpected err: %v", err)
			}
			if got == nil {
				t.Fatal("ValidatePinnedApps returned nil slice, want non-nil")
			}
			if !slices.Equal(got, tc.want) {
				t.Errorf("ValidatePinnedApps(%v) = %v, want %v", tc.in, got, tc.want)
			}
		})
	}
}

func TestParseAndMarshalPinnedApps_AndFilter(t *testing.T) {
	t.Parallel()
	raw, err := authutil.MarshalPinnedApps(nil)
	if err != nil {
		t.Fatalf("MarshalPinnedApps(nil): %v", err)
	}
	if raw != "[]" {
		t.Errorf("MarshalPinnedApps(nil) = %q, want []", raw)
	}

	raw, err = authutil.MarshalPinnedApps([]string{authutil.AppVault, authutil.AppChat})
	if err != nil {
		t.Fatalf("MarshalPinnedApps: %v", err)
	}
	if raw != `["vault","chat"]` {
		t.Errorf("MarshalPinnedApps = %q, want [vault,chat]", raw)
	}

	if got := authutil.ParsePinnedApps(""); got == nil || len(got) != 0 {
		t.Errorf("ParsePinnedApps empty = %#v, want non-nil empty", got)
	}
	if got := authutil.ParsePinnedApps("not-json"); got == nil || len(got) != 0 {
		t.Errorf("ParsePinnedApps invalid = %#v, want non-nil empty", got)
	}
	if got := authutil.ParsePinnedApps(`["vault","radio","chat","vault"]`); !slices.Equal(got, []string{authutil.AppVault, authutil.AppChat}) {
		t.Errorf("ParsePinnedApps = %v, want [vault chat]", got)
	}

	filtered := authutil.FilterPinnedApps(
		[]string{authutil.AppVault, authutil.AppPhotos, authutil.AppChat, authutil.AppVault},
		[]string{authutil.AppChat, authutil.AppVault},
	)
	if !slices.Equal(filtered, []string{authutil.AppVault, authutil.AppChat}) {
		t.Errorf("FilterPinnedApps = %v, want [vault chat]", filtered)
	}
	if empty := authutil.FilterPinnedApps([]string{authutil.AppPhotos}, []string{}); empty == nil || len(empty) != 0 {
		t.Errorf("FilterPinnedApps empty = %#v, want non-nil empty", empty)
	}
}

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
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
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

// holdAppsLock takes the apps lock in a transaction of its own and returns
// the function that releases it (#5132).
func holdAppsLock(t *testing.T, database *db.DatabaseSqlc) (release func()) {
	t.Helper()
	tx, err := database.Db.BeginTx(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.New(tx).LockAppGrants(context.Background()); err != nil {
		t.Fatal(err)
	}
	released := false
	release = func() {
		if !released {
			released = true
			_ = tx.Rollback()
		}
	}
	t.Cleanup(release)
	return release
}

// cspell:ignore locktype objsubid datname objid

// appsLockWaiters counts the transactions waiting on this schema's apps lock.
func appsLockWaiters(t *testing.T, database *db.DatabaseSqlc) int {
	t.Helper()
	var n int
	if err := database.Db.QueryRow(`SELECT COUNT(*) FROM pg_locks
		WHERE locktype = 'advisory' AND NOT granted AND objsubid = 1
			AND database = (SELECT oid FROM pg_database WHERE datname = current_database())
			AND objid = CAST(hashtext(current_schema() || ':user_app_grants')::BIGINT & 4294967295 AS OID)`).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// startQueued runs write in the background and returns once it waits on the
// held apps lock behind waiting others, failing if it finishes first: a writer
// that never takes the lock. The returned channel carries its error.
func startQueued(t *testing.T, database *db.DatabaseSqlc, waiting int, write func() error) <-chan error {
	t.Helper()
	done := make(chan error, 1)
	go func() { done <- write() }()
	deadline := time.Now().Add(10 * time.Second)
	for appsLockWaiters(t, database) <= waiting {
		select {
		case err := <-done:
			t.Fatalf("finished (%v) while another transaction held the apps lock: it does not take it", err)
		default:
		}
		if time.Now().After(deadline) {
			t.Fatal("never waited on the apps lock")
		}
		time.Sleep(5 * time.Millisecond)
	}
	return done
}

func wait(t *testing.T, done <-chan error) {
	t.Helper()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("still waiting after the apps lock was released")
	}
}

func newAccountParams(database *db.DatabaseSqlc, username string) authutil.CreateUserParams {
	return authutil.CreateUserParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: username,
		AuthKey: dbtest.AuthKey(username + "-password"), SaltSecret: dbtest.SaltSecret}
}

// TestAppWriters_TakeTheAppsLock: every writer of user_app_grants and
// users.apps_customized waits on the apps lock (#5132).
func TestAppWriters_TakeTheAppsLock(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	writers := map[string]func(t *testing.T, database *db.DatabaseSqlc) func() error{
		"SetDefaultApps": func(_ *testing.T, database *db.DatabaseSqlc) func() error {
			return func() error { _, err := authutil.SetDefaultApps(ctx, database, []string{"files"}); return err }
		},
		"SetUserApps": func(t *testing.T, database *db.DatabaseSqlc) func() error {
			mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
			return func() error {
				_, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{Database: database, Username: "bob", Apps: []string{"chat"}})
				return err
			}
		},
		"ResetUserApps": func(t *testing.T, database *db.DatabaseSqlc) func() error {
			mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
			return func() error { _, err := authutil.ResetUserApps(ctx, database, "bob"); return err }
		},
		"DeleteUser": func(t *testing.T, database *db.DatabaseSqlc) func() error {
			mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
			return func() error {
				_, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, Username: "bob"})
				return err
			}
		},
		"CreateUser": func(_ *testing.T, database *db.DatabaseSqlc) func() error {
			return func() error { _, err := authutil.CreateUser(ctx, newAccountParams(database, "bob")); return err }
		},
		"ApproveRequest": func(t *testing.T, database *db.DatabaseSqlc) func() error {
			mkStatusUser(t, database.Queries, "bob", authutil.StatusPending)
			return func() error {
				_, err := authutil.ApproveRequest(ctx, authutil.ApproveRequestParams{Database: database, Username: "bob", Files: vfstest.NewMemVFS("files")})
				return err
			}
		},
		"Setup": func(_ *testing.T, database *db.DatabaseSqlc) func() error {
			return func() error {
				_, err := authutil.Setup(ctx, authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"),
					Username: "owner", AuthKey: dbtest.AuthKey("owner-password"), SaltSecret: dbtest.SaltSecret})
				return err
			}
		},
	}
	for name, writer := range writers {
		t.Run(name, func(t *testing.T) {
			database := newTestDB(t)
			write := writer(t, database)
			release := holdAppsLock(t, database)
			done := startQueued(t, database, 0, write)
			release()
			wait(t, done)
		})
	}
}

// TestSetDefaultApps_ThenCustomize is a default change and an admin
// customizing a follower at once (#5132): the account ends up with exactly the
// apps chosen for it, never the default's as well.
func TestSetDefaultApps_ThenCustomize(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := newTestDB(t)
	for _, name := range []string{"bob", "amy"} {
		mkStatusUser(t, database.Queries, name, authutil.StatusActive)
		if _, err := authutil.ResetUserApps(ctx, database, name); err != nil {
			t.Fatal(err)
		}
	}
	release := holdAppsLock(t, database)
	setDefault := startQueued(t, database, 0, func() error {
		_, err := authutil.SetDefaultApps(ctx, database, []string{"photos", "docs"})
		return err
	})
	customize := startQueued(t, database, 1, func() error {
		_, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{Database: database, Username: "bob", Apps: []string{"chat"}})
		return err
	})
	release()
	wait(t, setDefault)
	wait(t, customize)

	if apps, customized := appsOf(t, database, "bob"); !customized || !slices.Equal(apps, []string{"chat"}) {
		t.Errorf("bob = %v customized %v; want [chat] customized", apps, customized)
	}
	if apps, customized := appsOf(t, database, "amy"); customized || !slices.Equal(apps, []string{"photos", "docs"}) {
		t.Errorf("amy = %v customized %v; want [photos docs] following", apps, customized)
	}
}

// TestResetUserApps_ThenSetDefaultApps: a reset racing a default change leaves
// the account with the new default (#5132).
func TestResetUserApps_ThenSetDefaultApps(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := newTestDB(t)
	mkStatusUser(t, database.Queries, "bob", authutil.StatusActive)
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{Database: database, Username: "bob", Apps: []string{"chat"}}); err != nil {
		t.Fatal(err)
	}
	release := holdAppsLock(t, database)
	reset := startQueued(t, database, 0, func() error { _, err := authutil.ResetUserApps(ctx, database, "bob"); return err })
	setDefault := startQueued(t, database, 1, func() error {
		_, err := authutil.SetDefaultApps(ctx, database, []string{"files"})
		return err
	})
	release()
	wait(t, reset)
	wait(t, setDefault)

	if apps, customized := appsOf(t, database, "bob"); customized || !slices.Equal(apps, []string{"files"}) {
		t.Errorf("bob = %v customized %v; want [files] following", apps, customized)
	}
}

// TestCreateUser_RacesSetDefaultApps: an account created while the default
// changes follows the new default, whichever goes first (#5132).
func TestCreateUser_RacesSetDefaultApps(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	for _, createFirst := range []bool{true, false} {
		database := newTestDB(t)
		create := func() error { _, err := authutil.CreateUser(ctx, newAccountParams(database, "bob")); return err }
		setDefault := func() error { _, err := authutil.SetDefaultApps(ctx, database, []string{"files"}); return err }
		if !createFirst {
			create, setDefault = setDefault, create
		}
		release := holdAppsLock(t, database)
		first := startQueued(t, database, 0, create)
		second := startQueued(t, database, 1, setDefault)
		release()
		wait(t, first)
		wait(t, second)

		if apps, customized := appsOf(t, database, "bob"); customized || !slices.Equal(apps, []string{"files"}) {
			t.Errorf("create first %v: bob = %v customized %v; want [files] following", createFirst, apps, customized)
		}
	}
}

// TestSetDefaultApps_ThenDeleteUser is a default change and a deletion of a
// follower at once (#5164): the deletion waits for the default change, which
// never sees the account disappear mid-write.
func TestSetDefaultApps_ThenDeleteUser(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := newTestDB(t)
	for _, name := range []string{"bob", "amy"} {
		mkStatusUser(t, database.Queries, name, authutil.StatusActive)
		if _, err := authutil.ResetUserApps(ctx, database, name); err != nil {
			t.Fatal(err)
		}
	}
	release := holdAppsLock(t, database)
	setDefault := startQueued(t, database, 0, func() error {
		_, err := authutil.SetDefaultApps(ctx, database, []string{"files"})
		return err
	})
	deleteBob := startQueued(t, database, 1, func() error {
		_, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, Username: "bob"})
		return err
	})
	release()
	wait(t, setDefault)
	wait(t, deleteBob)

	if apps, customized := appsOf(t, database, "amy"); customized || !slices.Equal(apps, []string{"files"}) {
		t.Errorf("amy = %v customized %v; want [files] following", apps, customized)
	}
}
