package admin

import (
	"errors"
	"github.com/autobutler-org/quark/pkg/util/updateutil"
	"os"
	"strings"
)

// UnitPath is where `quark install` writes the systemd unit.
const UnitPath = "/etc/systemd/system/quark.service"

// Reason says why the installation cannot be repaired from Quark.
type Reason string

const (
	// ReasonNone means a repair will work.
	ReasonNone Reason = ""
	// ReasonUnsupportedOS means the Quark is not running on Linux.
	ReasonUnsupportedOS Reason = "unsupported_os"
	// ReasonNotService means Quark is not running as its installed systemd
	// service, as the quark user, from /opt/quark/bin.
	ReasonNotService Reason = "not_service"
	// ReasonUnitOutdated means the installed unit predates the ExecStartPre
	// line that reapplies the system setup, so a restart would change nothing.
	// A one-time `sudo quark install` writes the current unit.
	ReasonUnitOutdated Reason = "unit_outdated"
)

// ErrUnavailable is returned by Repair when a repair would not work;
// GetStatus says why.
var ErrUnavailable = errors.New("the installation can't be repaired from Quark on this device")

// System is everything repairutil touches on the host, so tests can swap it.
type System struct {
	// Service reports why this process is not the installed Linux service
	// (ReasonUnsupportedOS or ReasonNotService), or ReasonNone.
	Service func() Reason
	// UnitPath is the installed systemd unit to inspect.
	UnitPath string
	// Restart schedules the exit that lets the service manager start the
	// process again, and returns at once so the response can go out first.
	// It returns updateutil.ErrUpdateInProgress when an update, restart or
	// repair is already under way.
	Restart func() error
}

// DefaultSystem is the real host.
func DefaultSystem() System {
	return System{
		Service:  serviceReason,
		UnitPath: UnitPath,
		Restart:  updateutil.ScheduleRestart,
	}
}

type GetStatusParams struct {
	System System
}

type GetStatusResult struct {
	// Available is whether a repair will work here.
	Available bool
	// Reason says why not, when Available is false.
	Reason Reason
}

// GetStatus reports whether a repair will work, checking the conditions in
// the order to fix them.
func GetStatus(params GetStatusParams) (GetStatusResult, error) {
	reason := unavailableReason(params.System)
	return GetStatusResult{Available: reason == ReasonNone, Reason: reason}, nil
}

type RepairParams struct {
	System System
}

// Repair schedules the restart and returns at once, so the caller can answer
// before the process exits. It refuses with ErrUnavailable when GetStatus
// would say no, and with updateutil.ErrUpdateInProgress when an update,
// restart or repair is already under way.
func Repair(params RepairParams) error {
	if unavailableReason(params.System) != ReasonNone {
		return ErrUnavailable
	}
	return params.System.Restart()
}

func unavailableReason(system System) Reason {
	if reason := system.Service(); reason != ReasonNone {
		return reason
	}
	if !unitReappliesSetup(system.UnitPath) {
		return ReasonUnitOutdated
	}
	return ReasonNone
}

// unitReappliesSetup reports whether the unit at path has an ExecStartPre that
// runs `install --system-only`. Reading it whole is fine: `quark install`
// writes it, and it is a few hundred bytes. A missing or unreadable unit
// cannot be shown to repair anything, so it counts as outdated.
func unitReappliesSetup(path string) bool {
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	for line := range strings.SplitSeq(string(data), "\n") {
		value, ok := strings.CutPrefix(strings.TrimSpace(line), "ExecStartPre=")
		if ok && strings.Contains(value, " install --system-only") {
			return true
		}
	}
	return false
}
