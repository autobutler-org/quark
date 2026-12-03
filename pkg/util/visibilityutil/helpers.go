package visibilityutil

import (
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// keyOf keys a photo the way the marks are stored, so "/a.jpg" and "a.jpg"
// name the same photo.
func keyOf(serial, relPath string) photoKey {
	return photoKey{serial: serial, relPath: accessutil.Canonical(relPath)}
}

// unlock opens the session's private collection for the window, sweeping
// the sessions whose window has passed, and returns when it closes.
func (s *UnlockStore) unlock(sessionID string, userID int64) time.Time {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	for id, entry := range s.sessions {
		if !now.Before(entry.until) {
			delete(s.sessions, id)
		}
	}
	until := now.Add(s.window)
	s.sessions[sessionID] = unlockEntry{userID: userID, until: until}
	return until
}
