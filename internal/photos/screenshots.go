package photos

import (
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// Screenshot clues read from the file's name and where it is, never from the
// picture: phones and computers name a screenshot "Screenshot_…" or "Screen
// Shot …", and Android files them in a Screenshots folder. The Screenshots
// collection preset (#3570) starts from the same clues, so a screenshot is the
// same file in the preset and in the cleanup review (#3500).
var (
	ScreenshotNamePatterns = []string{"Screenshot*", "Screen Shot*", "Screen_Shot*"}
	ScreenshotFolderNames  = []string{"Screenshots", "Screen Shots"}
)

// IsScreenshotPath reports whether a file's name or folder says it is a
// screenshot, by [ScreenshotNamePatterns] and [ScreenshotFolderNames].
func IsScreenshotPath(relPath string) bool {
	return NameMatchesPattern(path.Base(relPath), ScreenshotNamePatterns) ||
		InFolderNamed(relPath, ScreenshotFolderNames)
}

// NameMatchesPattern reports whether name matches one of patterns, ignoring
// case: a glob when the pattern has a glob character, a substring otherwise.
func NameMatchesPattern(name string, patterns []string) bool {
	name = strings.ToLower(name)
	return slices.ContainsFunc(patterns, func(pattern string) bool {
		pattern = strings.ToLower(pattern)
		if !strings.ContainsAny(pattern, "*?[") {
			return strings.Contains(name, pattern)
		}
		ok, _ := path.Match(pattern, name)
		return ok
	})
}

// InFolderNamed reports whether any folder above relPath has one of names,
// ignoring case.
func InFolderNamed(relPath string, names []string) bool {
	dir := path.Dir(accessutil.Canonical(relPath))
	if dir == "." {
		return false
	}
	return slices.ContainsFunc(strings.Split(dir, "/"), func(d string) bool {
		return slices.ContainsFunc(names, func(name string) bool { return strings.EqualFold(d, name) })
	})
}
