package settingsutil_test

import (
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

func TestRemoteAccessConfig_DefaultsAndPersists(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	store := settingsutil.NewStore(queries)

	want := settingsutil.RemoteAccessConfig{Mode: settingsutil.RemoteAccessAutobutler, AuthMode: settingsutil.RemoteAccessAuthProvision}
	if got := store.GetRemoteAccessConfig(); got != want {
		t.Errorf("unset config = %+v; want %+v", got, want)
	}
	if got := settingsutil.NewStore(nil).GetRemoteAccessConfig(); got != want {
		t.Errorf("unbound config = %+v; want %+v", got, want)
	}

	if err := store.SetHousehold("household", "token"); err != nil {
		t.Fatalf("SetHousehold: %v", err)
	}
	custom := settingsutil.RemoteAccessConfig{
		Mode:            settingsutil.RemoteAccessCustomHeadscale,
		ControlURL:      "https://hs.example.org",
		ProvisioningURL: "https://hs.example.org/provision",
		AuthMode:        settingsutil.RemoteAccessAuthManual,
	}
	if err := store.SetRemoteAccessConfig(custom, false); err != nil {
		t.Fatalf("SetRemoteAccessConfig: %v", err)
	}
	if got := settingsutil.NewStore(queries).GetRemoteAccessConfig(); got != custom {
		t.Errorf("stored config = %+v; want %+v", got, custom)
	}
	if household, token := store.GetHousehold(); household != "household" || token != "token" {
		t.Errorf("household = %q, %q; want it kept", household, token)
	}

	if err := store.SetRemoteAccessConfig(want, true); err != nil {
		t.Fatalf("SetRemoteAccessConfig: %v", err)
	}
	if household, token := store.GetHousehold(); household != "" || token != "" {
		t.Errorf("household = %q, %q; want it forgotten", household, token)
	}
	if got := store.GetRemoteAccessConfig(); got != want {
		t.Errorf("reset config = %+v; want %+v", got, want)
	}
}
