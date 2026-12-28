package photos

// SetTakenDatesPerList caps the capture dates one listing reads, for a test,
// and returns the restore.
func SetTakenDatesPerList(n int) (restore func()) {
	was := takenDatesPerList
	takenDatesPerList = n
	return func() { takenDatesPerList = was }
}

// RaceEnabled reports whether the tests were built with -race, for the tests in
// photos_test.
const RaceEnabled = raceEnabled
