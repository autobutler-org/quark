package settingsutil

import (
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func TestNetworkDriveEnabledDefaultsOffAndPersists(t *testing.T) {
	var nilStore *Store
	if nilStore.GetNetworkDriveEnabled() {
		t.Fatal("nil Store reported network drive enabled")
	}

	store := NewStore(dbtest.NewDB(t).Queries)
	if store.GetNetworkDriveEnabled() {
		t.Fatal("fresh Store reported network drive enabled, want false")
	}
	if err := store.SetNetworkDriveEnabled(true); err != nil {
		t.Fatalf("SetNetworkDriveEnabled(true): %v", err)
	}
	if !store.GetNetworkDriveEnabled() {
		t.Fatal("after enabling, GetNetworkDriveEnabled() = false, want true")
	}
	if err := store.SetNetworkDriveEnabled(false); err != nil {
		t.Fatalf("SetNetworkDriveEnabled(false): %v", err)
	}
	if store.GetNetworkDriveEnabled() {
		t.Fatal("after disabling, GetNetworkDriveEnabled() = true, want false")
	}
}
