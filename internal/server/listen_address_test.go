package server

import (
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// A QUARK_LISTEN_ADDRESS that is not an IP address stops startup with an
// error naming it, before a listener opens on every interface (#5428).
func TestStartServer_RejectsAListenAddressThatIsNotAnIP(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv(serverutil.ListenAddressEnv, "localhost")

	err := StartServer(nil, StartOptions{Insecure: true})
	if err == nil || !strings.Contains(err.Error(), serverutil.ListenAddressEnv) {
		t.Fatalf("StartServer error = %v; want one naming %s", err, serverutil.ListenAddressEnv)
	}
}
