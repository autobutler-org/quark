package books

import (
	"os"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// TestMain points the data directory at a temporary one, so that a test which
// reaches it never touches this computer's Quark. Tests keep their files in a
// testkit.NewTempStorage of their own instead, and run in parallel.
func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "quark-books-test-")
	if err != nil {
		panic(err)
	}
	if err := os.Setenv(storageutil.DataDirEnvVar, dir); err != nil {
		panic(err)
	}
	code := m.Run()
	_ = os.RemoveAll(dir)
	os.Exit(code)
}
