package settings

import (
	"os"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// TestMain records the address a default Quark serves on, HTTPS on 443, which
// the tailnet URL a connected node reports is built from (#5245).
func TestMain(m *testing.M) {
	serverutil.SetServingAddr(443, true)
	os.Exit(m.Run())
}
