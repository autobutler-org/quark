// cspell:words facetime

package photos

import (
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// MediaKind is a bit set of the kinds of media a photo or video is, for the
// Media types views in Photos (#4178). [MediaKinds] works it out from the
// file's name, type and headers, never its pixels.
type MediaKind int64

// The kinds of media Photos has a view for. A file can be several at once: a
// RAW selfie, or a slow-motion video.
const (
	// MediaKindVideo is a video, other than a Live Photo's companion clip.
	MediaKindVideo MediaKind = 1 << iota
	// MediaKindLive is a photo that plays: a Live Photo with its companion
	// video beside it, or a motion photo with the video inside it.
	MediaKindLive
	// MediaKindScreenshot is a screenshot, by [IsScreenshotPath] or by its
	// headers.
	MediaKindScreenshot
	// MediaKindRaw is a camera RAW file.
	MediaKindRaw
	// MediaKindPanorama is a panorama or a 360 photo, by [DetectProjection].
	MediaKindPanorama
	// MediaKindSelfie is a photo taken with a phone's front camera.
	MediaKindSelfie
	// MediaKindSlowMotion is a video recorded at [SlowMotionMinFrameRate] or
	// faster.
	MediaKindSlowMotion
)

// MediaKindNames maps each kind to the name the API and the app call it, in
// the order the app lists the views.
var MediaKindNames = []struct {
	Kind MediaKind
	Name string
}{
	{MediaKindVideo, "videos"},
	{MediaKindLive, "live"},
	{MediaKindScreenshot, "screenshots"},
	{MediaKindRaw, "raw"},
	{MediaKindPanorama, "panoramas"},
	{MediaKindSelfie, "selfies"},
	{MediaKindSlowMotion, "slow-motion"},
}

// ParseMediaKind reads a kind by its name in [MediaKindNames]. An empty name
// is the zero kind, which filters nothing; an unknown one is not ok.
func ParseMediaKind(name string) (kind MediaKind, ok bool) {
	if name == "" {
		return 0, true
	}
	for _, k := range MediaKindNames {
		if k.Name == name {
			return k.Kind, true
		}
	}
	return 0, false
}

// SlowMotionMinFrameRate is the frame rate, in frames per second, from which
// a video counts as slow motion. Phones record ordinary video at 24 to 60 and
// slow motion at 120 or 240.
const SlowMotionMinFrameRate = 120

// Screenshot clues read from the file's name and where it is, never from the
// picture: phones and computers name a screenshot "Screenshot_…" or "Screen
// Shot …", and Android files them in a Screenshots folder. The Screenshots
// collection preset (#3570) starts from the same clues, so a screenshot is
// the same file in the preset, the Media types view and the cleanup queue.
var (
	ScreenshotNamePatterns = []string{"Screenshot*", "Screen Shot*", "Screen_Shot*"}
	ScreenshotFolderNames  = []string{"Screenshots", "Screen Shots"}
)

// Screen shapes a PNG with no camera in its headers must have to count as a
// screenshot by its size alone: its long side over its short side, from a
// 16:10 laptop screen to a phone's 21:9, and a short side no smaller than an
// old phone's screen.
const (
	screenMinAspect = 1.6
	screenMaxAspect = 2.34
	screenMinShort  = 640
)

// MediaFacts is what [MediaKinds] reads about one file: values already known,
// so it never opens the file.
type MediaFacts struct {
	// RelPath is the file's path on its device.
	RelPath string
	// MimeType is the file's type by its extension.
	MimeType string
	// HasLiveVideo is the listing's Live Photo or motion photo flag.
	HasLiveVideo bool
	// Exif is the photo's decoded headers, nil when they were not read or
	// hold nothing.
	Exif *ExifData
	// FrameRate is a video's frame rate from its container header, zero when
	// it was not read.
	FrameRate float64
}

// MediaKinds works out the kinds of media a file is from its name, type and
// headers. It is the one matcher for every kind: the listing calls it with
// the name and type alone, the backfill with the headers too, and what the
// backfill finds is stored, so a view is a query and not a walk.
func MediaKinds(f MediaFacts) MediaKind {
	var kinds MediaKind
	if strings.HasPrefix(f.MimeType, "video/") {
		kinds |= MediaKindVideo
		if f.FrameRate >= SlowMotionMinFrameRate {
			kinds |= MediaKindSlowMotion
		}
	}
	if f.HasLiveVideo {
		kinds |= MediaKindLive
	}
	if IsRawFile(f.RelPath) {
		kinds |= MediaKindRaw
	}
	if IsScreenshotPath(f.RelPath) || isScreenshotByHeaders(f.RelPath, f.Exif) {
		kinds |= MediaKindScreenshot
	}
	if DetectProjection(f.Exif) != nil {
		kinds |= MediaKindPanorama
	}
	if f.Exif != nil && isFrontCamera(f.Exif.LensModel) {
		kinds |= MediaKindSelfie
	}
	return kinds
}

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

// isScreenshotByHeaders reports what a screenshot's headers give away: iOS
// writes "Screenshot" into EXIF UserComment, and a PNG with no camera named
// in it and the shape of a screen is one too. A JPEG at a screen's size is
// more often a saved picture, so size alone counts only for a PNG.
func isScreenshotByHeaders(relPath string, exif *ExifData) bool {
	if exif == nil {
		return false
	}
	if strings.Contains(strings.ToLower(exif.UserComment), "screenshot") {
		return true
	}
	if !strings.EqualFold(path.Ext(relPath), ".png") || exif.Make != "" || exif.Model != "" {
		return false
	}
	long, short := max(exif.Width, exif.Height), min(exif.Width, exif.Height)
	if short < screenMinShort {
		return false
	}
	aspect := float64(long) / float64(short)
	return aspect >= screenMinAspect && aspect <= screenMaxAspect
}

// isFrontCamera reports whether a lens name is a phone's front camera:
// iPhones write "iPhone 15 front camera 2.69mm f/1.9", and older Macs and
// iPads "FaceTime HD Camera". Many Android phones write no lens at all, so
// their selfies are not found.
func isFrontCamera(lens string) bool {
	lens = strings.ToLower(lens)
	return strings.Contains(lens, "front camera") || strings.Contains(lens, "facetime")
}

// CountMediaKindsParams names the library whose media kinds are counted.
type CountMediaKindsParams struct {
	// Library is the caller's library as [ListPhotos] lists it: its access,
	// folders, collection and visibility. Videos are counted whatever its
	// IncludeVideos says, and Kind and the paging fields are ignored.
	Library ListPhotosParams
}

// CountMediaKindsResult is how many of the caller's photos and videos are
// each kind of media.
type CountMediaKindsResult struct {
	// Counts maps a kind's name in [MediaKindNames] to how many are that kind.
	// Every kind is present, zero included.
	Counts map[string]int
	// Pending is how many have not had their headers read yet. They count
	// only under the kinds their name and type give them until the backfill
	// reaches them.
	Pending int
}

// CountMediaKinds counts the caller's library by media kind, for the Media
// types section of Photos to list the views that have something in them
// (#4178). It reads the stored kinds and never opens a file.
func CountMediaKinds(params CountMediaKindsParams) (CountMediaKindsResult, error) {
	library := params.Library
	if library.Collection == visibilityutil.CollectionPrivate && !library.Visibility.Unlocked() {
		return CountMediaKindsResult{}, visibilityutil.ErrLocked
	}
	library.IncludeVideos, library.Kind = true, 0
	items, err := libraryItems(library, false)
	if err != nil {
		return CountMediaKindsResult{}, err
	}
	if library.Keep != nil {
		items = slices.DeleteFunc(items, func(p PhotoSummary) bool { return !library.Keep(p) })
	}
	kindsOf, err := mediaKindsOf(library)
	if err != nil {
		return CountMediaKindsResult{}, err
	}
	result := CountMediaKindsResult{Counts: make(map[string]int, len(MediaKindNames))}
	for _, k := range MediaKindNames {
		result.Counts[k.Name] = 0
	}
	for _, item := range items {
		kinds, read := kindsOf(item)
		if !read && !storageutil.IsTrashPath(item.RelPath) {
			result.Pending++
		}
		for _, k := range MediaKindNames {
			if kinds&k.Kind != 0 {
				result.Counts[k.Name]++
			}
		}
	}
	return result, nil
}
