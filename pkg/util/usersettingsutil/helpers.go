package usersettingsutil

import (
	"encoding/json"
	"io"
	"os"
	"path/filepath"
)

// legacyDir is where the settings files of a Quark from before the settings
// moved into the database are.
func legacyDir(dataDir string) string {
	return filepath.Join(dataDir, "user-settings")
}

// readLegacyFile returns the settings one legacy file holds, as the JSON the
// user_settings table stores. Like Load it is lenient about fields this build
// does not know, and it reads no more than MaxRequestBytes.
func readLegacyFile(dir, name string) (string, error) {
	f, err := os.Open(filepath.Join(dir, name))
	if err != nil {
		return "", err
	}
	defer f.Close()
	var s Settings
	if err := json.NewDecoder(io.LimitReader(f, MaxRequestBytes)).Decode(&s); err != nil {
		return "", err
	}
	data, err := json.Marshal(s)
	return string(data), err
}

// lookBackKeyBytes is how much of a photo's hash LookBackKey keeps: eight
// bytes, sixteen hex digits, which one account's dismissals never collide in.
const lookBackKeyBytes = 8

// validLookBackKey reports whether key is one LookBackKey could have
// written: sixteen lowercase hex digits.
func validLookBackKey(key string) bool {
	if len(key) != 2*lookBackKeyBytes {
		return false
	}
	for _, r := range key {
		if (r < '0' || r > '9') && (r < 'a' || r > 'f') {
			return false
		}
	}
	return true
}
