package settingsutil_test

import (
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// TestPhotoMapDefaults_DefaultOnAndRoundTrip checks the defaults start on when
// unset, update both fields atomically in one settings row, survive a reload,
// and leave unrelated settings untouched.
func TestPhotoMapDefaults_DefaultOnAndRoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	wantDefault := settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: true}
	if got := store.GetPhotoMapDefaults(); got != wantDefault {
		t.Fatalf("unset defaults = %+v, want %+v", got, wantDefault)
	}
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}

	first := settingsutil.PhotoMapDefaults{Enabled: false, OpenStreetMapAllowed: true}
	if err := store.SetPhotoMapDefaults(first); err != nil {
		t.Fatalf("SetPhotoMapDefaults(%+v): %v", first, err)
	}
	store, queries := openTestStore(t, path)
	if got := store.GetPhotoMapDefaults(); got != first {
		t.Errorf("after reload = %+v, want %+v", got, first)
	}
	if !store.GetRemoteAccess() {
		t.Error("setting photo map defaults lost an unrelated setting")
	}

	raw, err := queries.GetSetting(t.Context(), "photoMapDefaults")
	if err != nil {
		t.Fatalf("expected photoMapDefaults stored in one row: %v", err)
	}
	var stored settingsutil.PhotoMapDefaults
	if err := json.Unmarshal([]byte(raw), &stored); err != nil || stored != first {
		t.Errorf("stored photoMapDefaults = %q (%+v, err=%v), want %+v", raw, stored, err, first)
	}
	for _, legacyKey := range []string{"photoMapEnabled", "photoMapOpenStreetMapAllowed"} {
		if _, err := queries.GetSetting(t.Context(), legacyKey); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("separate row %s exists (err=%v); want single atomic photoMapDefaults row", legacyKey, err)
		}
	}

	second := settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: false}
	if err := store.SetPhotoMapDefaults(second); err != nil {
		t.Fatalf("SetPhotoMapDefaults(%+v): %v", second, err)
	}
	store, _ = openTestStore(t, path)
	if got := store.GetPhotoMapDefaults(); got != second {
		t.Errorf("after second reload = %+v, want %+v", got, second)
	}
	if !store.GetRemoteAccess() {
		t.Error("second update lost an unrelated setting")
	}
}

// TestPhotoMapDefaults_FailsClosedWhenUnreadable checks that unbound or
// unreadable settings turn both defaults off so nothing reaches a third party.
func TestPhotoMapDefaults_FailsClosedWhenUnreadable(t *testing.T) {
	wantClosed := settingsutil.PhotoMapDefaults{Enabled: false, OpenStreetMapAllowed: false}
	var unbound *settingsutil.Store
	if got := unbound.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("unbound defaults = %+v, want %+v", got, wantClosed)
	}
	if err := unbound.SetPhotoMapDefaults(settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: true}); !errors.Is(err, settingsutil.ErrNotBound) {
		t.Errorf("SetPhotoMapDefaults unbound = %v, want ErrNotBound", err)
	}

	path := settingsFile(t)
	if err := os.WriteFile(path, []byte("{not json"), 0600); err != nil {
		t.Fatal(err)
	}
	badStore, _ := openTestStore(t, path)
	if got := badStore.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("unreadable settings file defaults = %+v, want %+v", got, wantClosed)
	}

	path2 := settingsFile(t)
	corruptStore, queries := openTestStore(t, path2)
	if err := queries.SetSetting(t.Context(), db.SetSettingParams{
		Key:   "photoMapDefaults",
		Value: `"not-an-object"`,
	}); err != nil {
		t.Fatal(err)
	}
	if got := corruptStore.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("corrupt photoMapDefaults row = %+v, want %+v", got, wantClosed)
	}
}
