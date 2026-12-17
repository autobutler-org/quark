package ratelimitutil

import "context"

// MaxGuardRecords exposes the failure table's bound to the external tests.
const MaxGuardRecords = maxGuardRecords

// Records reports how many failure records the guard holds, so the external
// tests can see the table shrink when forgotten records are swept.
func (g *LoginGuard) Records() int {
	if g.db != nil {
		n, err := g.db.Queries.CountLoginGuardRecords(context.Background())
		if err != nil {
			return -1
		}
		return int(n)
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	return len(g.records)
}
