package sidecarutil

// lockStripes is how many mutexes a Manager spreads files over.
const lockStripes = 64

// pendingDir is a folder on one device that a file was trashed from.
type pendingDir struct {
	serial string
	dir    string
}
