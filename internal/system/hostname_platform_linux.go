//go:build linux

package system

import (
	"github.com/autobutler-org/quark/pkg/util/updateutil"
	"os"
)

// hostnameUnavailableReason checks, in the order to fix them, that this Quark is the
// installed service and that `quark install` has written the helper.
func hostnameUnavailableReason() Reason {
	if !updateutil.RunningAsInstalledService() {
		return ReasonNotService
	}
	if _, err := os.Stat(HostnameHelperPath); err != nil {
		return ReasonHelperMissing
	}
	return ReasonNone
}
