package authutil

import (
	"context"
	"database/sql"
	"errors"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
)

type stubLandingAppQuerier struct {
	db.Querier
	user        db.User
	userErr     error
	granted     []string
	grantsErr   error
	saved       *db.SetUserLandingAppParams
	savedPins   *db.SetUserPinnedAppsParams
	setErr      error
	setPinsErr  error
	grantsReads int
}

func (s *stubLandingAppQuerier) GetUserByID(_ context.Context, _ int64) (db.User, error) {
	return s.user, s.userErr
}

func (s *stubLandingAppQuerier) ListUserAppGrants(_ context.Context, _ int64) ([]string, error) {
	s.grantsReads++
	return s.granted, s.grantsErr
}

func (s *stubLandingAppQuerier) SetUserLandingApp(_ context.Context, arg db.SetUserLandingAppParams) error {
	if s.setErr != nil {
		return s.setErr
	}
	s.saved = &arg
	return nil
}

func (s *stubLandingAppQuerier) SetUserPinnedApps(_ context.Context, arg db.SetUserPinnedAppsParams) error {
	if s.setPinsErr != nil {
		return s.setPinsErr
	}
	s.savedPins = &arg
	return nil
}

func TestSetUserLandingAppTx(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	strPtr := func(s string) *string { return &s }

	t.Run("sets granted app", func(t *testing.T) {
		q := &stubLandingAppQuerier{
			user:    db.User{ID: 7},
			granted: []string{AppFiles, AppChat},
		}
		got, err := setUserLandingAppTx(ctx, q, 7, strPtr(AppChat))
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got == nil || *got != AppChat {
			t.Fatalf("got %v, want %q", got, AppChat)
		}
		if q.saved == nil || !q.saved.LandingApp.Valid || q.saved.LandingApp.String != AppChat {
			t.Fatalf("saved = %+v, want Valid=%q", q.saved, AppChat)
		}
	})

	t.Run("empty string clears to NULL without reading grants", func(t *testing.T) {
		q := &stubLandingAppQuerier{user: db.User{ID: 7}}
		got, err := setUserLandingAppTx(ctx, q, 7, strPtr(""))
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got != nil {
			t.Fatalf("got %q, want nil", *got)
		}
		if q.grantsReads != 0 {
			t.Errorf("grantsReads = %d, want 0", q.grantsReads)
		}
		if q.saved == nil || q.saved.LandingApp.Valid {
			t.Fatalf("saved = %+v, want Valid=false", q.saved)
		}
	})

	t.Run("nil clears to NULL", func(t *testing.T) {
		q := &stubLandingAppQuerier{user: db.User{ID: 7}}
		got, err := setUserLandingAppTx(ctx, q, 7, nil)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got != nil || q.saved == nil || q.saved.LandingApp.Valid {
			t.Fatalf("got %v saved %+v, want nil / Valid=false", got, q.saved)
		}
	})

	t.Run("unknown app refuses before lookup", func(t *testing.T) {
		q := &stubLandingAppQuerier{userErr: errors.New("should not query")}
		_, err := setUserLandingAppTx(ctx, q, 7, strPtr("radio"))
		if !errors.Is(err, ErrInvalidApp) {
			t.Fatalf("err = %v, want ErrInvalidApp", err)
		}
	})

	t.Run("not-granted app refuses and writes nothing", func(t *testing.T) {
		q := &stubLandingAppQuerier{
			user:    db.User{ID: 7},
			granted: []string{AppFiles},
		}
		_, err := setUserLandingAppTx(ctx, q, 7, strPtr(AppVault))
		if !errors.Is(err, ErrLandingAppNotGranted) {
			t.Fatalf("err = %v, want ErrLandingAppNotGranted", err)
		}
		if q.saved != nil {
			t.Fatalf("saved %+v on refused call", q.saved)
		}
	})

	t.Run("missing user returns ErrUserNotFound", func(t *testing.T) {
		q := &stubLandingAppQuerier{userErr: sql.ErrNoRows}
		_, err := setUserLandingAppTx(ctx, q, 999, nil)
		if !errors.Is(err, ErrUserNotFound) {
			t.Fatalf("err = %v, want ErrUserNotFound", err)
		}
	})
}

func TestSetUserAppPrefsTx(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	strPtr := func(s string) *string { return &s }

	t.Run("landing-only preserves stored pins and writes only landing_app", func(t *testing.T) {
		q := &stubLandingAppQuerier{
			user:    db.User{ID: 7, PinnedApps: `["vault","chat"]`},
			granted: []string{AppFiles, AppChat},
		}
		got, err := setUserAppPrefsTx(ctx, q, 7, true, strPtr(AppChat), false, nil)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got.LandingApp == nil || *got.LandingApp != AppChat {
			t.Fatalf("LandingApp = %v, want chat", got.LandingApp)
		}
		if !slices.Equal(got.PinnedApps, []string{AppChat}) {
			t.Errorf("PinnedApps = %v, want filtered [chat]", got.PinnedApps)
		}
		if q.saved == nil || !q.saved.LandingApp.Valid || q.saved.LandingApp.String != AppChat {
			t.Errorf("saved landing = %+v, want chat", q.saved)
		}
		if q.savedPins != nil {
			t.Errorf("expected SetUserPinnedApps not called, got %+v", q.savedPins)
		}
	})

	t.Run("pins-only preserves landing_app and writes deduplicated ordered pins", func(t *testing.T) {
		q := &stubLandingAppQuerier{
			user: db.User{
				ID:         7,
				LandingApp: sql.NullString{String: AppPhotos, Valid: true},
			},
			granted: []string{AppFiles, AppPhotos, AppChat, AppVault},
		}
		got, err := setUserAppPrefsTx(ctx, q, 7, false, nil, true, []string{AppVault, AppChat, AppVault})
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got.LandingApp == nil || *got.LandingApp != AppPhotos {
			t.Errorf("LandingApp = %v, want photos preserved", got.LandingApp)
		}
		if !slices.Equal(got.PinnedApps, []string{AppVault, AppChat}) {
			t.Errorf("PinnedApps = %v, want [vault chat]", got.PinnedApps)
		}
		if q.saved != nil {
			t.Errorf("expected SetUserLandingApp not called, got %+v", q.saved)
		}
		if q.savedPins == nil || q.savedPins.PinnedApps != `["vault","chat"]` {
			t.Errorf("savedPins = %+v, want [vault chat]", q.savedPins)
		}
	})

	t.Run("combined atomic update validates both before writing anything", func(t *testing.T) {
		q := &stubLandingAppQuerier{
			user:    db.User{ID: 7},
			granted: []string{AppFiles, AppPhotos},
		}
		_, err := setUserAppPrefsTx(ctx, q, 7, true, strPtr(AppPhotos), true, []string{AppFiles, AppVault})
		if !errors.Is(err, ErrPinnedAppNotGranted) {
			t.Fatalf("err = %v, want ErrPinnedAppNotGranted", err)
		}
		if q.saved != nil || q.savedPins != nil {
			t.Fatalf("refused combined update wrote landing=%+v pins=%+v", q.saved, q.savedPins)
		}
	})

	t.Run("clearing pins with empty slice skips grant reads", func(t *testing.T) {
		q := &stubLandingAppQuerier{user: db.User{ID: 7, PinnedApps: `["files"]`}}
		got, err := setUserAppPrefsTx(ctx, q, 7, false, nil, true, []string{})
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if q.grantsReads != 0 {
			t.Errorf("grantsReads = %d, want 0", q.grantsReads)
		}
		if got.PinnedApps == nil || len(got.PinnedApps) != 0 {
			t.Errorf("PinnedApps = %#v, want empty non-nil", got.PinnedApps)
		}
		if q.savedPins == nil || q.savedPins.PinnedApps != "[]" {
			t.Errorf("savedPins = %+v, want []", q.savedPins)
		}
	})

	t.Run("unknown pin app refuses before lookup", func(t *testing.T) {
		q := &stubLandingAppQuerier{userErr: errors.New("should not query")}
		_, err := setUserAppPrefsTx(ctx, q, 7, false, nil, true, []string{"radio"})
		if !errors.Is(err, ErrInvalidApp) {
			t.Fatalf("err = %v, want ErrInvalidApp", err)
		}
	})
}
