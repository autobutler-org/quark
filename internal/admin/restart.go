package admin

import (
	"errors"
	"github.com/autobutler-org/quark/pkg/util/updateutil"
	"os"
	"strconv"
)

// SupervisedEnv names the variable an operator sets to a true value
// (strconv.ParseBool) to say a supervisor starts Quark again after it exits.
const SupervisedEnv = "QUARK_RESTART_SUPERVISED"

// Reason says why Quark cannot restart itself here.
type RestartReason string

const (
	// ReasonNone means a restart will work.
	RestartReasonNone RestartReason = ""
	// ReasonNotSupervised means nothing is known to start Quark again after
	// it exits: it is not the installed service and SupervisedEnv is not set.
	RestartReasonNotSupervised RestartReason = "not_supervised"
)

// ErrUnsupervised is returned by Restart when nothing would start Quark again.
var ErrUnsupervised = errors.New("nothing on this device would start Quark again, so it can't restart itself")

type RestartStatus struct {
	// Available is whether a restart will bring Quark back.
	Available bool
	// Reason says why not, when Available is false.
	Reason RestartReason
}

// GetRestartStatus reports whether a restart will bring Quark back.
func GetRestartStatus() RestartStatus {
	if !supervised() {
		return RestartStatus{Reason: RestartReasonNotSupervised}
	}
	return RestartStatus{Available: true}
}

// Restart schedules the exit and returns at once, so the caller can answer
// before the process exits about two seconds later. It refuses with
// ErrUnsupervised when GetStatus would say no, and with
// updateutil.ErrUpdateInProgress when an update, restart or repair is already
// under way.
func Restart() error {
	if !supervised() {
		return ErrUnsupervised
	}
	return updateutil.ScheduleRestart()
}

// supervised reports whether something starts Quark again after it exits.
func supervised() bool {
	if updateutil.RunningAsInstalledService() {
		return true
	}
	on, err := strconv.ParseBool(os.Getenv(SupervisedEnv))
	return err == nil && on
}
