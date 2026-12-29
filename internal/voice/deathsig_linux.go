package voice

import "syscall"

// childAttr has the kernel kill LiveKit when Quark dies without stopping it.
// The signal follows the thread that started the child, so that thread has to
// live as long as the child does.
func childAttr() *syscall.SysProcAttr {
	return &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
}
