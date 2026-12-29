package admin

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"sync"
	"time"
)

// SupervisedEnv names the variable an operator sets to a true value
// (strconv.ParseBool) to say a supervisor starts Quark again after it exits.
const SupervisedEnv = "QUARK_RESTART_SUPERVISED"

// RestartReason says why Quark cannot restart itself here.
type RestartReason string

const (
	// RestartReasonNone means a restart will work.
	RestartReasonNone RestartReason = ""
	// RestartReasonNotSupervised means nothing is known to start Quark again after
	// it exits: it is not running under systemd and SupervisedEnv is not set.
	RestartReasonNotSupervised RestartReason = "not_supervised"
	// RestartReasonMultiInstance means the server runs in multi-instance mode,
	// where container restarts are managed by the orchestrator (#2969).
	RestartReasonMultiInstance RestartReason = "multi_instance"
)

// What a restart takes down, as GET /admin/restart reports it.
const (
	// RestartsDevice means the whole device reboots.
	RestartsDevice = "device"
	// RestartsQuark means only the Quark process restarts.
	RestartsQuark = "quark"
)

var (
	// ErrUnsupervised is returned by Restart when nothing would start Quark again.
	ErrUnsupervised = errors.New("nothing on this device would start Quark again, so it can't restart itself")
	// ErrRestartInProgress is returned when a restart has already been scheduled.
	ErrRestartInProgress = errors.New("a restart is already in progress")
	// ErrRestartMultiInstance is returned when restarting an individual instance
	// is requested in multi-instance mode.
	ErrRestartMultiInstance = errors.New("restarting an individual instance is unavailable in multi-instance mode; restart containers through your orchestrator")
)

var (
	restartMu         sync.Mutex
	restartInProgress bool
	restartDelay      = 2 * time.Second
	processExit       = os.Exit
)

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
// ErrUnsupervised when GetRestartStatus would say no, and with
// ErrRestartInProgress when a restart is already under way.
func Restart() error {
	if !supervised() {
		return ErrUnsupervised
	}
	return ScheduleRestart()
}

// ScheduleRestart claims the in-progress guard and runs the exit in the
// background so overlapping restart requests do not pile up. It returns
// ErrRestartInProgress when a restart is already pending. The guard stays
// claimed until the process exits.
func ScheduleRestart() error {
	restartMu.Lock()
	if restartInProgress {
		restartMu.Unlock()
		return ErrRestartInProgress
	}
	restartInProgress = true
	// Read the exit seam and pause before starting the goroutine so a test
	// that swaps them and restores them on cleanup cannot have its scheduled
	// restart pick up the real os.Exit after it has ended (#4652).
	delay := restartDelay
	exit := processExit
	restartMu.Unlock()
	go exitAfter(delay, exit)
	return nil
}

// ExitForRestart exits the process after a short pause so the process manager
// (systemd's Restart=always, Docker's unless-stopped, or launchd) starts Quark
// again. The pause lets the HTTP response reach the client first.
func ExitForRestart() {
	restartMu.Lock()
	delay := restartDelay
	exit := processExit
	restartMu.Unlock()
	exitAfter(delay, exit)
}

func exitAfter(delay time.Duration, exit func(int)) {
	fmt.Println("Exiting to allow process manager (launchctl/systemd) to restart...")
	time.Sleep(delay)
	exit(0)
}

// SetRestartExitForTest replaces the exit a scheduled restart performs and
// drops its pause, so a test can count restarts without ending the process.
// The returned function restores both and clears the in-progress guard.
func SetRestartExitForTest(exit func(int)) (restore func()) {
	restartMu.Lock()
	previousExit := processExit
	previousDelay := restartDelay
	processExit = exit
	restartDelay = 0
	restartMu.Unlock()
	return func() {
		restartMu.Lock()
		processExit = previousExit
		restartDelay = previousDelay
		restartInProgress = false
		restartMu.Unlock()
	}
}

// supervised reports whether something starts Quark again after it exits.
func supervised() bool {
	if os.Getenv("INVOCATION_ID") != "" {
		return true
	}
	on, err := strconv.ParseBool(os.Getenv(SupervisedEnv))
	return err == nil && on
}
