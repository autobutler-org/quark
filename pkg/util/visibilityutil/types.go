package visibilityutil

import "time"

// photoKey is a photo as the marks key it: device serial and canonical path.
type photoKey struct {
	serial  string
	relPath string
}

// unlockEntry is one session's open private collection.
type unlockEntry struct {
	userID int64
	until  time.Time
}
