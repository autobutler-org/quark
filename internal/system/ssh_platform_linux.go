//go:build linux

package system

import (
	"github.com/autobutler-org/quark/pkg/util/updateutil"
	"os"
	"path/filepath"
	"strings"
)

const (
	sshdPath   = "/usr/sbin/sshd"
	passwdPath = "/etc/passwd"
)

// sshUnavailableReason checks, in the order to fix them, that this Quark is the
// installed service and that the host pieces SSH access needs are there.
func sshUnavailableReason() Reason {
	if !updateutil.RunningAsInstalledService() {
		return ReasonNotService
	}
	if _, err := os.Stat(sshdPath); err != nil {
		return ReasonSSHDMissing
	}
	if _, err := os.Stat(SSHHelperPath); err != nil {
		return ReasonHelperMissing
	}
	if !hasLoginShell(passwdPath, LoginUser) {
		return ReasonNoLoginShell
	}
	return ReasonNone
}

// hasLoginShell reports whether username's shell in the passwd file at path
// lets a login through. nologin and false do not; an empty field means
// /bin/sh.
func hasLoginShell(path, username string) bool {
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	for line := range strings.SplitSeq(string(data), "\n") {
		fields := strings.Split(line, ":")
		if len(fields) != 7 || fields[0] != username {
			continue
		}
		switch filepath.Base(fields[6]) {
		case "nologin", "false":
			return false
		default:
			return true
		}
	}
	return false
}
