package photos

import (
	"cmp"
	"slices"
)

// The cleanup review (#3500) is one queue of what a person may want to
// delete: bursts, screenshots and very large videos. It only lists. Every
// delete is the person's own choice, made per item or per set, and goes to
// the trash through the endpoints that already do: a burst frame through
// [MergeDuplicate] into the frame the set keeps, anything else through the
// file delete. Nothing in the queue is chosen from a picture's content: a
// burst is [GroupStacks]' capture times and stored dHashes, a screenshot
// [MediaKindScreenshot] as the Screenshots view (#4178) decides it, a large
// video its size.

// LargeVideoMinBytes is the size from which a video counts as very large: a
// few minutes of 4K from a phone.
const LargeVideoMinBytes int64 = 256 << 20

// MaxCleanupItems is the most bursts, screenshots or large videos the queue
// lists in each section. The section's total still counts every one.
const MaxCleanupItems = 200

// CleanupItem is one photo or video in the cleanup queue. Favorite and
// AlbumIDs are the caller's own, for the confirmation to say what a burst's
// kept frame gains when the others go (#4185).
type CleanupItem struct {
	DuplicateCopy
	FileName string `json:"fileName"`
	Size     int64  `json:"size"`
	// MTime is when the file arrived, in Unix seconds.
	MTime int64 `json:"mtime"`
	// TakenAt is the capture date in Unix seconds, zero when unknown.
	TakenAt int64 `json:"takenAt,omitempty"`
	IsVideo bool  `json:"isVideo,omitempty"`
	// DurationMs is a large video's length, zero when it could not be read.
	DurationMs int64 `json:"durationMs,omitempty"`
}

// CleanupBurst is one burst: frames taken within a second of each other
// that look alike, by [GroupStacks]. Photos come in the grid's order, the
// frame the grid shows first.
type CleanupBurst struct {
	// ID is the burst's [StackInfo.ID].
	ID     string        `json:"id"`
	Photos []CleanupItem `json:"photos"`
}

// CleanupQueue is the cleanup review's three sections.
type CleanupQueue struct {
	// Bursts, newest first.
	Bursts     []CleanupBurst `json:"bursts"`
	BurstTotal int            `json:"burstTotal"`
	// Screenshots, newest first. A frame of a burst is left to its burst, so
	// a set can never lose its last frame from here.
	Screenshots     []CleanupItem `json:"screenshots"`
	ScreenshotTotal int           `json:"screenshotTotal"`
	// LargeVideos are the videos of at least [LargeVideoMinBytes], largest
	// first.
	LargeVideos     []CleanupItem `json:"largeVideos"`
	LargeVideoTotal int           `json:"largeVideoTotal"`
}

// ListCleanup builds the cleanup queue over the library params describes,
// with its stacks and its videos. Sort, Order, Stacks and IncludeVideos are
// its own; the rest (Access, Visibility, Collection, Folders) say whose
// library it is. Bursts need Queries: without it there are none.
func ListCleanup(params ListPhotosParams) (CleanupQueue, error) {
	params.Sort, params.Order = SortTaken, OrderDesc
	params.Stacks, params.IncludeVideos = true, true
	library, _, err := sortedLibrary(params)
	if err != nil {
		return CleanupQueue{}, err
	}
	kindsOf, err := mediaKindsOf(params)
	if err != nil {
		return CleanupQueue{}, err
	}

	queue := CleanupQueue{Bursts: []CleanupBurst{}, Screenshots: []CleanupItem{}, LargeVideos: []CleanupItem{}}
	var videos []PhotoSummary
	bursts := map[string]int{}
	for _, p := range library {
		switch {
		case p.StackKind == StackKindBurst:
			i, seen := bursts[p.StackID]
			if !seen {
				i = len(queue.Bursts)
				bursts[p.StackID] = i
				queue.Bursts = append(queue.Bursts, CleanupBurst{ID: p.StackID})
			}
			queue.Bursts[i].Photos = append(queue.Bursts[i].Photos, cleanupItem(p))
		case p.IsVideo:
			if p.Size >= LargeVideoMinBytes {
				videos = append(videos, p)
			}
		case isScreenshot(kindsOf, p):
			queue.Screenshots = append(queue.Screenshots, cleanupItem(p))
		}
	}

	queue.BurstTotal, queue.ScreenshotTotal, queue.LargeVideoTotal = len(queue.Bursts), len(queue.Screenshots), len(videos)
	queue.Bursts = queue.Bursts[:min(len(queue.Bursts), MaxCleanupItems)]
	queue.Screenshots = queue.Screenshots[:min(len(queue.Screenshots), MaxCleanupItems)]
	slices.SortStableFunc(videos, func(a, b PhotoSummary) int { return cmp.Compare(b.Size, a.Size) })
	videos = videos[:min(len(videos), MaxCleanupItems)]
	fillDurations(params, videos)
	for _, v := range videos {
		queue.LargeVideos = append(queue.LargeVideos, cleanupItem(v))
	}

	if params.Queries != nil {
		for _, burst := range queue.Bursts {
			copies := make([]DuplicateCopy, len(burst.Photos))
			for i, p := range burst.Photos {
				copies[i] = p.DuplicateCopy
			}
			if err := markCallerRows(params.Ctx, params.Queries, params.Access.Principal().UserID, copies); err != nil {
				return CleanupQueue{}, err
			}
			for i := range burst.Photos {
				burst.Photos[i].DuplicateCopy = copies[i]
			}
		}
	}
	return queue, nil
}

// isScreenshot reports whether p is in the Screenshots view.
func isScreenshot(kindsOf func(PhotoSummary) (MediaKind, bool), p PhotoSummary) bool {
	kinds, _ := kindsOf(p)
	return kinds&MediaKindScreenshot != 0
}

// cleanupItem is p as the queue lists it.
func cleanupItem(p PhotoSummary) CleanupItem {
	return CleanupItem{
		DuplicateCopy: DuplicateCopy{
			DuplicatePhoto: DuplicatePhoto{DeviceSerial: p.Serial, RelPath: p.RelPath},
			AlbumIDs:       []int64{},
		},
		FileName:   p.FileName,
		Size:       p.Size,
		MTime:      p.MTime,
		TakenAt:    p.TakenAt,
		IsVideo:    p.IsVideo,
		DurationMs: p.DurationMs,
	}
}
