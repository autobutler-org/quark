//go:build race

package photos

// raceEnabled reports whether the tests were built with -race, which slows
// pixel loops roughly tenfold, so a wall-clock budget there measures the
// detector and the runner's load rather than the code (#4652).
const raceEnabled = true
