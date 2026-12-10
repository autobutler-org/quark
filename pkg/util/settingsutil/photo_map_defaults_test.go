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
	settingsutil.ResetForTesting(path)
	t.Cleanup(func() { settingsutil.ResetForTesting("") })

	wantDefault := settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: true}
	if got := settingsutil.GetPhotoMapDefaults(); got != wantDefault {
		t.Fatalf("unset defaults = %+v, want %+v", got, wantDefault)
	}
	if err := settingsutil.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}

	first := settingsutil.PhotoMapDefaults{Enabled: false, OpenStreetMapAllowed: true}
	if err := settingsutil.SetPhotoMapDefaults(first); err != nil {
		t.Fatalf("SetPhotoMapDefaults(%+v): %v", first, err)
	}
	settingsutil.ResetForTesting(path)
	if got := settingsutil.GetPhotoMapDefaults(); got != first {
		t.Errorf("after reload = %+v, want %+v", got, first)
	}
	if !settingsutil.GetRemoteAccess() {
		t.Error("setting photo map defaults lost an unrelated setting")
	}

	raw, err := settingsutil.QueriesForTesting().GetSetting(t.Context(), "photoMapDefaults")
	if err != nil {
		t.Fatalf("expected photoMapDefaults stored in one row: %v", err)
	}
	var stored settingsutil.PhotoMapDefaults
	if err := json.Unmarshal([]byte(raw), &stored); err != nil || stored != first {
		t.Errorf("stored photoMapDefaults = %q (%+v, err=%v), want %+v", raw, stored, err, first)
	}
	for _, legacyKey := range []string{"photoMapEnabled", "photoMapOpenStreetMapAllowed"} {
		if _, err := settingsutil.QueriesForTesting().GetSetting(t.Context(), legacyKey); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("separate row %s exists (err=%v); want single atomic photoMapDefaults row", legacyKey, err)
		}
	}

	second := settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: false}
	if err := settingsutil.SetPhotoMapDefaults(second); err != nil {
		t.Fatalf("SetPhotoMapDefaults(%+v): %v", second, err)
	}
	settingsutil.ResetForTesting(path)
	if got := settingsutil.GetPhotoMapDefaults(); got != second {
		t.Errorf("after second reload = %+v, want %+v", got, second)
	}
	if !settingsutil.GetRemoteAccess() {
		t.Error("second update lost an unrelated setting")
	}
}

// TestPhotoMapDefaults_FailsClosedWhenUnreadable checks that unbound or
// unreadable settings turn both defaults off so nothing reaches a third party.
func TestPhotoMapDefaults_FailsClosedWhenUnreadable(t *testing.T) {
	t.Cleanup(func() { settingsutil.ResetForTesting("") })

	settingsutil.ResetForTesting("")
	wantClosed := settingsutil.PhotoMapDefaults{Enabled: false, OpenStreetMapAllowed: false}
	if got := settingsutil.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("unbound defaults = %+v, want %+v", got, wantClosed)
	}
	if err := settingsutil.SetPhotoMapDefaults(settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: true}); !errors.Is(err, settingsutil.ErrNotBound) {
		t.Errorf("SetPhotoMapDefaults unbound = %v, want ErrNotBound", err)
	}

	path := settingsFile(t)
	if err := os.WriteFile(path, []byte("{not json"), 0600); err != nil {
		t.Fatal(err)
	}
	settingsutil.ResetForTesting(path)
	if got := settingsutil.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("unreadable settings file defaults = %+v, want %+v", got, wantClosed)
	}

	path2 := settingsFile(t)
	settingsutil.ResetForTesting(path2)
	if err := settingsutil.QueriesForTesting().SetSetting(t.Context(), db.SetSettingParams{
		Key:   "photoMapDefaults",
		Value: `"not-an-object"`,
	}); err != nil {
		t.Fatal(err)
	}
	if got := settingsutil.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("corrupt photoMapDefaults row = %+v, want %+v", got, wantClosed)
	}
}
