package photoutil

import (
	"cmp"
	"context"
	"fmt"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

// The kinds of stack the grid shows as one tile (#4184).
const (
	// StackKindRaw is a camera's RAW+JPEG pair: the same picture saved twice.
	StackKindRaw = "raw"
	// StackKindBurst is a run of frames taken within a second of each other
	// that look alike. A burst shot in RAW+JPEG is a burst.
	StackKindBurst = "burst"
)

// burstGap is the most time between two frames of one burst. Capture dates
// are often stored to the second, so frames a few hundred milliseconds apart
// can read a whole second apart.
const burstGap = time.Second

// burstThreshold is the Hamming distance under which two frames' dHashes look
// alike enough to be one burst: tighter than the duplicates page's default,
// since time already narrowed the candidates and two different photos taken
// a second apart must stay apart.
const burstThreshold = 8

// StackMember is one photo the grouping looks at, with the metadata it groups
// by. Videos are not members: a stack is of stills.
type StackMember struct {
	// Photo is the device serial and canonical path.
	Photo DuplicatePhoto
	// TakenAt is the EXIF capture date, zero when unknown. A photo without
	// one can still be half of a RAW+JPEG pair, but never a burst frame.
	TakenAt time.Time
	// DHash is the stored perceptual hash in hex, empty when unknown.
	DHash string
}

// StackInfo is where a photo stands in its stack.
type StackInfo struct {
	// ID names the stack: its first member's serial and path, joined by a
	// colon. It stays the same however the grid is sorted, so a client can
	// remember a stack it was told to unstack or the pick it chose.
	ID string
	// Kind is StackKindRaw or StackKindBurst.
	Kind string
	// Rank orders the stack's members, 0 for the photo its tile shows by
	// default: the first frame of a burst, the JPEG of a pair.
	Rank int
}

// GroupStacksParams is the photos to group.
type GroupStacksParams struct {
	Members []StackMember
}

// GroupStacksResult maps every photo in a stack of two or more to its place
// in it. A photo in no stack is absent.
type GroupStacksResult struct {
	Stacks map[DuplicatePhoto]StackInfo
}

// GroupStacks finds the RAW+JPEG pairs and bursts among Members (#4184), from
// metadata alone. A pair is a RAW file and a JPEG or HEIC in the same folder
// with the same name but for the extension. A burst is a run of photos in the
// same folder, each taken within burstGap of one before it and with a dHash
// within burstThreshold bits of that one's. Pairs and bursts that share a
// photo are one stack.
func GroupStacks(params GroupStacksParams) GroupStacksResult {
	members := params.Members
	parent := make([]int, len(members))
	for i := range parent {
		parent[i] = i
	}
	var find func(int) int
	find = func(i int) int {
		if parent[i] != i {
			parent[i] = find(parent[i])
		}
		return parent[i]
	}
	burst := map[int]bool{}
	union := func(a, b int, isBurst bool) {
		ra, rb := find(a), find(b)
		if ra != rb {
			parent[rb] = ra
			burst[ra] = burst[ra] || burst[rb]
		}
		if isBurst {
			burst[ra] = true
		}
	}

	// RAW+JPEG pairs: the same path but for the extension.
	pairs := map[DuplicatePhoto][]int{}
	for i, m := range members {
		if IsRawFile(m.Photo.RelPath) || canHaveLiveVideo(m.Photo.RelPath) {
			key := liveVideoKey(m.Photo.DeviceSerial, m.Photo.RelPath)
			pairs[key] = append(pairs[key], i)
		}
	}
	for _, group := range pairs {
		if slices.ContainsFunc(group, func(i int) bool { return IsRawFile(members[i].Photo.RelPath) }) &&
			slices.ContainsFunc(group, func(i int) bool { return !IsRawFile(members[i].Photo.RelPath) }) {
			for _, i := range group[1:] {
				union(group[0], i, false)
			}
		}
	}

	// Bursts: per folder, in capture order, each frame against the frames
	// taken up to burstGap before it. Looking back past the one just before
	// lets a burst shot in RAW+JPEG link JPEG to JPEG even when a RAW's hash,
	// made from its converted preview, sits a little further off.
	folders := map[DuplicatePhoto][]int{}
	for i, m := range members {
		if !m.TakenAt.IsZero() && m.DHash != "" {
			key := DuplicatePhoto{DeviceSerial: m.Photo.DeviceSerial, RelPath: strings.ToLower(path.Dir(m.Photo.RelPath))}
			folders[key] = append(folders[key], i)
		}
	}
	for _, frames := range folders {
		slices.SortFunc(frames, func(a, b int) int { return compareMembers(members[a], members[b]) })
		for n, b := range frames {
			for k := n - 1; k >= 0; k-- {
				a := frames[k]
				if members[b].TakenAt.Sub(members[a].TakenAt) > burstGap {
					break
				}
				if find(a) != find(b) && nearDuplicateHex(members[a].DHash, members[b].DHash, burstThreshold) {
					union(a, b, true)
				}
			}
		}
	}

	stacks := map[int][]int{}
	for i := range members {
		root := find(i)
		stacks[root] = append(stacks[root], i)
	}
	result := map[DuplicatePhoto]StackInfo{}
	for root, group := range stacks {
		if len(group) < 2 {
			continue
		}
		slices.SortFunc(group, func(a, b int) int { return compareMembers(members[a], members[b]) })
		// The pick leads: the first frame that is not a RAW, so a pair shows
		// its JPEG and a RAW+JPEG burst its first JPEG.
		if pick := slices.IndexFunc(group, func(i int) bool { return !IsRawFile(members[i].Photo.RelPath) }); pick > 0 {
			group = append([]int{group[pick]}, slices.Delete(slices.Clone(group), pick, pick+1)...)
		}
		first := slices.MinFunc(group, func(a, b int) int {
			return cmp.Compare(members[a].Photo.RelPath, members[b].Photo.RelPath)
		})
		kind := StackKindRaw
		if burst[root] {
			kind = StackKindBurst
		}
		id := members[first].Photo.DeviceSerial + ":" + members[first].Photo.RelPath
		for rank, i := range group {
			result[members[i].Photo] = StackInfo{ID: id, Kind: kind, Rank: rank}
		}
	}
	return GroupStacksResult{Stacks: result}
}

// compareMembers orders photos by capture date, an unknown one last, then by
// path.
func compareMembers(a, b StackMember) int {
	if a.TakenAt.IsZero() != b.TakenAt.IsZero() {
		if a.TakenAt.IsZero() {
			return 1
		}
		return -1
	}
	if c := a.TakenAt.Compare(b.TakenAt); c != 0 {
		return c
	}
	return cmp.Compare(a.Photo.RelPath, b.Photo.RelPath)
}

// StackSignalsParams names where the grouping's metadata is stored.
type StackSignalsParams struct {
	Ctx     context.Context
	Queries db.Querier
}

// StackSignalsResult is the capture date and dHash stored for every photo
// that has either, keyed by serial and canonical path.
type StackSignalsResult struct {
	Signals map[DuplicatePhoto]StackMember
}

// StackSignals reads the capture dates and dHashes the photo scan stored
// (#4184). It reads nothing from the photos themselves.
func StackSignals(params StackSignalsParams) (StackSignalsResult, error) {
	taken, err := TakenDates(TakenDatesParams(params))
	if err != nil {
		return StackSignalsResult{}, err
	}
	states, err := params.Queries.ListPhotoHashStates(params.Ctx)
	if err != nil {
		return StackSignalsResult{}, fmt.Errorf("list photo hashes: %w", err)
	}
	signals := make(map[DuplicatePhoto]StackMember, len(states))
	for _, row := range states {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		signals[key] = StackMember{Photo: key, TakenAt: taken.Dates[key], DHash: row.Dhash.String}
	}
	return StackSignalsResult{Signals: signals}, nil
}

// OrderStacks moves every stack's members together, at the place its
// highest-ordered member holds in items, pick first and the rest in rank
// order (#4184). Everything else keeps its order. So a grid that pages
// through items finds a stack in one run, which a page break can only cut
// in two, and the client draws the run as one tile.
func OrderStacks[T any](items []T, key func(T) DuplicatePhoto, stacks map[DuplicatePhoto]StackInfo) []T {
	if len(stacks) == 0 {
		return items
	}
	members := map[string][]T{}
	for _, item := range items {
		if info, ok := stacks[key(item)]; ok {
			members[info.ID] = append(members[info.ID], item)
		}
	}
	ordered := make([]T, 0, len(items))
	for _, item := range items {
		info, ok := stacks[key(item)]
		if !ok {
			ordered = append(ordered, item)
			continue
		}
		run, pending := members[info.ID]
		if !pending {
			continue
		}
		delete(members, info.ID)
		slices.SortStableFunc(run, func(a, b T) int { return cmp.Compare(stacks[key(a)].Rank, stacks[key(b)].Rank) })
		ordered = append(ordered, run...)
	}
	return ordered
}
