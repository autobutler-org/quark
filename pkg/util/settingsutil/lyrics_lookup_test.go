package settingsutil_test

import (
	"errors"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// TestLyricsLookup_DefaultOffAndRoundTrip checks the lookup starts off, that
// turning it on survives a reload, and that it leaves other settings alone.
func TestLyricsLookup_DefaultOffAndRoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	if got := store.GetLyricsLookup(); got.Enabled {
		t.Fatalf("unset lookup = %+v, want off", got)
	}
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if err := store.SetLyricsLookup(settingsutil.LyricsLookup{Enabled: true}); err != nil {
		t.Fatalf("SetLyricsLookup: %v", err)
	}
	store, _ = openTestStore(t, path)
	if got := store.GetLyricsLookup(); !got.Enabled {
		t.Errorf("after reload = %+v, want on", got)
	}
	if !store.GetRemoteAccess() {
		t.Error("setting the lyrics lookup lost an unrelated setting")
	}
	if err := store.SetLyricsLookup(settingsutil.LyricsLookup{}); err != nil {
		t.Fatal(err)
	}
	if got := store.GetLyricsLookup(); got.Enabled {
		t.Errorf("after turning off = %+v, want off", got)
	}
}

// TestLyricsLookup_FailsClosedWhenUnbound checks a store with no database
// answers off and refuses a write.
func TestLyricsLookup_FailsClosedWhenUnbound(t *testing.T) {
	unbound := &settingsutil.Store{}
	if got := unbound.GetLyricsLookup(); got.Enabled {
		t.Errorf("unbound lookup = %+v, want off", got)
	}
	if err := unbound.SetLyricsLookup(settingsutil.LyricsLookup{Enabled: true}); !errors.Is(err, settingsutil.ErrNotBound) {
		t.Errorf("SetLyricsLookup unbound = %v, want ErrNotBound", err)
	}
}
