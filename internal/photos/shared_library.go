package photos

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// SharedLibraryFolder is the folder in a group's own folder that holds the
// household's shared library (#4181).
const SharedLibraryFolder = "Shared library"

// UnderShared is the under query parameter that lists only the shared
// library.
const UnderShared = "shared"

// SharedLibrary is the household's shared library as one caller has it. The
// zero value is a library that is off, or that the caller is not in.
type SharedLibrary struct {
	GroupID   int64
	GroupName string
	// Path is the library's folder on the internal drive, empty when off.
	Path string
}

// Contains reports whether a file is in the library.
func (l SharedLibrary) Contains(serial, relPath string) bool {
	return l.Path != "" && serial == "" && strings.HasPrefix(accessutil.Canonical(relPath), l.Path+"/")
}

// SharedLibraryPath is where a group's shared library sits, or empty for a
// name from before group names had to be one path segment, which has no
// folder.
func SharedLibraryPath(groupName string) string {
	folder := authutil.GroupsDirName + "/" + groupName
	if accessutil.Canonical(folder) != folder || !accessutil.IsGroupRoot("", folder) {
		return ""
	}
	return folder + "/" + SharedLibraryFolder
}

// LoadSharedLibrary reads the shared library the caller is in: zero when an
// admin has not turned it on, when its group is gone, and when the caller
// cannot write its folder, so nothing tells those apart. Only the group is
// stored and the path comes from its current name, so a rename follows.
func LoadSharedLibrary(ctx context.Context, queries db.Querier, access accessutil.Access) (SharedLibrary, error) {
	settings, err := settingsutil.NewStore(queries).Load()
	if err != nil {
		return SharedLibrary{}, err
	}
	if settings.SharedLibraryGroup == 0 {
		return SharedLibrary{}, nil
	}
	group, err := queries.GetGroup(ctx, settings.SharedLibraryGroup)
	if errors.Is(err, sql.ErrNoRows) {
		return SharedLibrary{}, nil
	}
	if err != nil {
		return SharedLibrary{}, fmt.Errorf("read the shared library's group: %w", err)
	}
	folder := SharedLibraryPath(group.Name)
	if folder == "" || !access.Check("", folder, accessutil.Write).Allowed {
		return SharedLibrary{}, nil
	}
	return SharedLibrary{GroupID: group.ID, GroupName: group.Name, Path: folder}, nil
}

// StemKey is a file name without its extension, lowercased: what the files
// of a Live Photo or a RAW+JPEG pair have in common.
func StemKey(name string) string {
	return liveVideoKey("", name).RelPath
}

// PairedFiles returns the files among sameStem, names in name's folder with
// its [StemKey], that are one photo with it: a Live Photo's video, and the
// other half of a RAW+JPEG pair. Both hang on a HEIC or JPEG, so without one
// nothing is paired, and two of those are only paired by a RAW file.
func PairedFiles(name string, sameStem []string) []string {
	still, raw := canHaveLiveVideo(name), IsRawFile(name)
	if !still && !raw && !isVideoName(name) {
		return nil
	}
	hasStill, hasRaw := still, raw
	for _, other := range sameStem {
		hasStill = hasStill || canHaveLiveVideo(other)
		hasRaw = hasRaw || IsRawFile(other)
	}
	if !hasStill {
		return nil
	}
	var paired []string
	for _, other := range sameStem {
		otherStill := canHaveLiveVideo(other)
		if other == name || (still && otherStill && !hasRaw) {
			continue
		}
		if otherStill || IsRawFile(other) || isVideoName(other) {
			paired = append(paired, other)
		}
	}
	return paired
}

func isVideoName(name string) bool {
	return storageutil.DetermineFileTypeFromPath(name) == storageutil.FileTypeVideo
}

// CaptureDate is when a photo was taken, corrections included, in the zone it
// was taken in or the Quark's own when that is unknown. It is zero for a file
// that does not say, such as a video.
func CaptureDate(ctx context.Context, queries db.Querier, registry vfs.Registry, serial, relPath string) (time.Time, error) {
	date, err := DateOverride(ctx, queries, serial, relPath)
	if err == nil && date == nil {
		date, err = originalDate(ctx, queries, registry, serial, relPath)
	}
	if err != nil || date == nil {
		return time.Time{}, err
	}
	if date.OffsetMinutes == nil {
		return date.TakenAt.In(time.Local), nil
	}
	return date.TakenAt.In(time.FixedZone("", *date.OffsetMinutes*60)), nil
}
