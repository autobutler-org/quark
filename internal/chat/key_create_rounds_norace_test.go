//go:build !race

package chat_test

// keyCreateRounds is how many times
// TestCreateKeyVersion_ConcurrentLoserIsVersionConflict races two members.
func keyCreateRounds() int { return 100 }
