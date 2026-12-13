//go:build race

package chat_test

// keyCreateRounds is how many times
// TestCreateKeyVersion_ConcurrentLoserIsVersionConflict races two members.
//
// Each round builds a fresh database and channel, which the race detector
// slows to about two seconds: a hundred rounds took 213 of the package's 540
// seconds under -race (#4652). Ten still let the detector watch the two
// creates collide, and the full hundred run without -race.
func keyCreateRounds() int { return 10 }
