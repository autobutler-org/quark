//go:build !linux

package voice

import "syscall"

// childAttr is empty: only Linux ties a child's life to its parent's.
// ponytail: on a developer's Mac, killing Quark with SIGKILL leaves LiveKit
// running. Both hosts Quark ships for are Linux.
func childAttr() *syscall.SysProcAttr { return nil }
