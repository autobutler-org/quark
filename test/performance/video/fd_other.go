//go:build !linux && !darwin

package videoperf

// OpenFDCount reports that per-process FD counting is unavailable on this OS.
func OpenFDCount() (int, string, error) {
	return 0, "unsupported", nil
}
