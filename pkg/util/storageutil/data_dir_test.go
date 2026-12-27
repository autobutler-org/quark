package storageutil_test

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestDataDirOverride(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv(storageutil.DataDirEnvVar, "")
	derived := storageutil.GetDataDir()
	device := storageutil.GetDataDirForDevice("/mnt/usb")

	dir := filepath.Join(t.TempDir(), "cloud")
	t.Setenv(storageutil.DataDirEnvVar, dir+"/")
	if got := storageutil.GetDataDir(); got != dir {
		t.Errorf("GetDataDir() = %q, want %q", got, dir)
	}
	if got := storageutil.GetDataDirForDevice("/"); got != dir {
		t.Errorf(`GetDataDirForDevice("/") = %q, want %q`, got, dir)
	}
	if got := storageutil.GetDataDirForDevice("/mnt/usb"); got != device {
		t.Errorf("a drive's data dir moved to %q, want %q", got, device)
	}

	for _, bad := range []string{"cloud", "./cloud", "/", "//"} {
		t.Setenv(storageutil.DataDirEnvVar, bad)
		if got := storageutil.GetDataDir(); got != derived {
			t.Errorf("GetDataDir() with %q = %q, want the default %q", bad, got, derived)
		}
		if err := storageutil.ValidateDataDir(); err == nil || !strings.Contains(err.Error(), storageutil.DataDirEnvVar) {
			t.Errorf("ValidateDataDir() with %q = %v, want an error naming the variable", bad, err)
		}
	}
}

// A directory that already holds something else is refused: Quark clears old
// entries from the tmp directory inside its data dir.
func TestValidateDataDirRefusesAForeignDirectory(t *testing.T) {
	for _, tc := range []struct {
		name    string
		entries []string
		ok      bool
	}{
		{name: "empty", ok: true},
		{name: "new filesystem", entries: []string{"lost+found"}, ok: true},
		{name: "a Quark data dir", entries: []string{"certs", "files", "tmp"}, ok: true},
		{name: "someone else's", entries: []string{"projects", "tmp"}},
	} {
		dir := t.TempDir()
		for _, entry := range tc.entries {
			if err := os.Mkdir(filepath.Join(dir, entry), 0o755); err != nil {
				t.Fatal(err)
			}
		}
		t.Setenv(storageutil.DataDirEnvVar, dir)
		if err := storageutil.ValidateDataDir(); (err == nil) != tc.ok {
			t.Errorf("%s: ValidateDataDir() = %v, want ok = %v", tc.name, err, tc.ok)
		}
	}
	t.Setenv(storageutil.DataDirEnvVar, filepath.Join(t.TempDir(), "not-made-yet"))
	if err := storageutil.ValidateDataDir(); err != nil {
		t.Errorf("a directory not made yet: %v", err)
	}
	t.Setenv(storageutil.DataDirEnvVar, "")
	if err := storageutil.ValidateDataDir(); err != nil {
		t.Errorf("unset: %v", err)
	}
}
