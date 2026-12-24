package settingsutil

// LyricsLookupKey is the settings table key holding the household's choice
// about looking up lyrics online.
const LyricsLookupKey = "music.lyricsLookup"

// LyricsLookup is what an admin chose for looking up lyrics online.
type LyricsLookup struct {
	// Enabled is whether a person may ask the Quark to look up one song's
	// lyrics online. Off sends nothing anywhere.
	Enabled bool `json:"enabled"`
}

// GetLyricsLookup returns the household's choice about looking up lyrics
// online. Unset or unreadable settings answer off.
func (s *Store) GetLyricsLookup() LyricsLookup {
	loaded, err := s.Load()
	if err != nil || loaded.LyricsLookup == nil {
		return LyricsLookup{}
	}
	return *loaded.LyricsLookup
}

// SetLyricsLookup persists the household's choice about looking up lyrics
// online in one settings row.
func (s *Store) SetLyricsLookup(cfg LyricsLookup) error {
	return s.set(LyricsLookupKey, cfg)
}
