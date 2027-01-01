package storageutil_test

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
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

// The state directory is the data directory until it is set, and setting it
// leaves the data directory where it was.
func TestStateDir(t *testing.T) {
	data, state := t.TempDir(), t.TempDir()
	t.Setenv(storageutil.DataDirEnvVar, data)
	for _, tc := range []struct {
		value, want string
		ok          bool
	}{
		{value: "", want: data, ok: true},
		{value: state, want: state, ok: true},
		{value: "state", want: data},
		{value: "/", want: data},
	} {
		t.Setenv(storageutil.StateDirEnvVar, tc.value)
		if got := storageutil.GetStateDir(); got != tc.want {
			t.Errorf("GetStateDir() with %q = %q, want %q", tc.value, got, tc.want)
		}
		if err := storageutil.ValidateStateDir(); (err == nil) != tc.ok {
			t.Errorf("ValidateStateDir() with %q = %v, want ok = %v", tc.value, err, tc.ok)
		}
		if got := storageutil.GetDataDir(); got != data {
			t.Errorf("GetDataDir() with a state dir of %q = %q, want %q", tc.value, got, data)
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

func TestIsDeviceIO(t *testing.T) {
	t.Parallel()
	for _, err := range []error{
		syscall.EIO,
		syscall.ENODEV,
		syscall.ENXIO,
		storageutil.ErrDeviceIO,
		&os.PathError{Op: "stat", Path: "/run/media/quark/usb/file", Err: syscall.EIO},
		fmt.Errorf("wrapped: %w", syscall.ENXIO),
	} {
		if !storageutil.IsDeviceIO(err) {
			t.Errorf("IsDeviceIO(%v) = false, want true", err)
		}
	}
	for _, err := range []error{
		nil,
		os.ErrNotExist,
		syscall.ENOSPC,
		syscall.EACCES,
	} {
		if storageutil.IsDeviceIO(err) {
			t.Errorf("IsDeviceIO(%v) = true, want false", err)
		}
	}
}
