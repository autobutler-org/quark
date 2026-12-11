package photoutil

import (
	"context"
	"database/sql"
	"fmt"
	"log"
	"path"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/pptxutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/videoutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const defaultLimit = 50
const maxLimit = 200

// Sort field and order values ListPhotos and the album-items listing accept.
// An unrecognized value falls back to SortAdded / OrderDesc, the historical
// fixed order (#2509). SortTaken orders by the EXIF capture date, where one is
// known, and by the date added otherwise (#2592). SortSize orders by file
// size, for the storage view's biggest items (#4189).
const (
	SortAdded = "added"
	SortName  = "name"
	SortTaken = "taken"
	SortSize  = "size"

	OrderAsc  = "asc"
	OrderDesc = "desc"
)

// PhotoSummary is a photo or video file as the listing endpoints report it.
type PhotoSummary struct {
	RelPath  string `json:"relPath"`
	FileName string `json:"fileName"`
	Size     int64  `json:"size"`
	MTime    int64  `json:"mtime"`
	Serial   string `json:"serial"`
	// HasLiveVideo marks a photo that plays: a Live Photo with its companion
	// video beside it, or a motion photo with the video in its own file
	// (#3502), once that file has been looked at.
	HasLiveVideo bool `json:"hasLiveVideo,omitempty"`
	// TakenAt is the EXIF capture date in Unix seconds, set under SortTaken
	// for a photo whose date is known (#2592). A photo whose EXIF has not been
	// read yet is read by the listing itself, so a fresh upload carries its
	// date the first time it is listed (#3356).
	TakenAt int64 `json:"takenAt,omitempty"`
	// IsVideo marks a video, which the library lists beside its photos
	// (#3428). A Live Photo's companion video is not listed on its own; it
	// sets its photo's HasLiveVideo instead.
	IsVideo bool `json:"isVideo,omitempty"`
	// DurationMs is a video's length in milliseconds, read from its headers
	// for the page being returned. Zero for a photo, and for a video whose
	// container the device cannot parse.
	DurationMs int64 `json:"durationMs,omitempty"`
	// StackID names the RAW+JPEG pair or burst the photo belongs to, set
	// under Stacks for a photo in one (#4184). A stack's members arrive
	// together, its pick first, so a client draws the run as one tile.
	StackID string `json:"stackId,omitempty"`
	// StackKind is StackKindRaw or StackKindBurst, beside StackID.
	StackKind string `json:"stackKind,omitempty"`
	// Projection is ProjectionPanorama or ProjectionSphere for a photo whose
	// file has been read and found to be one, for the grid to mark (#4505).
	// Empty, and left out, for a flat photo and one not read yet.
	Projection string `json:"projection,omitempty" enums:"panorama,sphere"`
}

// ListPhotosParams describes one page of the photo library.
type ListPhotosParams struct {
	// Ctx bounds the VFS listing.
	Ctx context.Context
	// Registry lists through the VFS, one namespace per device.
	Registry vfs.Registry
	// Serial restricts the listing to one device, empty for all of them.
	Serial string
	// Access drops the photos the caller cannot read, before sorting and
	// paging, so a page stays full and Total counts only what they can see.
	Access accessutil.Access
	// Sort is SortAdded (default), SortName or SortTaken; Order is OrderDesc
	// (default) or OrderAsc. Anything else is treated as the default for that
	// field.
	Sort  string
	Order string
	// Queries reads the capture dates SortTaken orders by, and records the
	// ones the listing reads, and reads which photos hold an embedded video and
	// which are panoramas. Nil sorts SortTaken by the date added alone and
	// marks no motion photo and no panorama.
	Queries db.Querier
	// Query keeps the photos whose file name contains it, ignoring case.
	// Blank keeps every photo. Total counts the matches, so a caller pages
	// the whole result with Offset and Limit (#3523).
	Query string
	// Offset and Limit page the sorted result.
	Offset int
	Limit  int
	// Index answers the listing from memory when one has been built; nil
	// walks the VFS.
	Index *indexutil.FileIndex
	// IncludeVideos lists videos beside the photos (#3428). It is opt-in so a
	// client that can only open an image, such as an app installed before
	// videos were listed, never gets one; the hashing backfill leaves it off
	// too, since a video has nothing to hash or read EXIF from.
	IncludeVideos bool
	// Visibility is the caller's archive and private collection (#3499). The
	// zero View hides nothing, which is what background work gets.
	Visibility visibilityutil.View
	// Collection picks what is listed: visibilityutil.CollectionLibrary (the
	// everyday library, without the caller's archived and private photos),
	// CollectionArchived or CollectionPrivate. The private collection needs
	// Visibility unlocked, or ListPhotos returns visibilityutil.ErrLocked.
	Collection string
	// Stacks marks the RAW+JPEG pairs and bursts (#4184) with StackID and
	// moves each stack's members together, pick first. Without Queries only
	// pairs are found: a burst needs the stored capture dates and dHashes.
	Stacks bool
	// Folders is the caller's choice of folders that feed Photos (#4172). Nil
	// lists every folder; the backfill and the library export pass nil, so
	// duplicates and exports still cover the whole drive.
	Folders *FolderFilter
	// AddedSince keeps only the photos added at or after it, by the same
	// date the SortAdded order uses, for the Recently added view (#4180).
	// Zero keeps every photo.
	AddedSince time.Time
	// Keep, when set, leaves out every photo it answers false for, before
	// sorting and paging, so Total counts only what it keeps. A rule-based
	// collection's rules are applied here (#3570).
	Keep func(PhotoSummary) bool
	// SkipDurations leaves DurationMs unset, for a caller that reports no
	// duration and would otherwise have every video on its page probed.
	SkipDurations bool
}

// ListPhotosResult is a page of photos plus the pagination metadata.
type ListPhotosResult struct {
	Photos []PhotoSummary
	Total  int
	Offset int
	Limit  int
	// PendingDates counts the photos, across the whole library, whose EXIF
	// has still not been read under SortTaken: this listing read as many as
	// it may, and they sort by their date added until a later one reads them
	// (#3356).
	PendingDates int
}

// ParsePagination reads the offset and limit query parameters, falling back to
// the defaults for anything missing or unparseable and clamping the page size
// to the maximum.
func ParsePagination(offsetRaw, limitRaw string) (offset, limit int) {
	offset = 0
	if parsed, err := strconv.Atoi(offsetRaw); err == nil && parsed >= 0 {
		offset = parsed
	}
	limit = defaultLimit
	if parsed, err := strconv.Atoi(limitRaw); err == nil && parsed > 0 {
		limit = parsed
	}
	return offset, min(limit, maxLimit)
}

// ParseSort reads the sort query parameter, falling back to SortAdded for
// anything unrecognized.
func ParseSort(raw string) string {
	switch raw {
	case SortName, SortTaken, SortSize:
		return raw
	}
	return SortAdded
}

// ParseAddedWithinDays reads the addedWithinDays query parameter into the
// AddedSince that many days before now. Missing, unparseable or not positive
// is the zero time, which keeps every photo.
func ParseAddedWithinDays(raw string, now time.Time) time.Time {
	days, err := strconv.Atoi(raw)
	if err != nil || days <= 0 {
		return time.Time{}
	}
	return now.AddDate(0, 0, -days)
}

// TakenDatesParams names where capture dates are stored.
type TakenDatesParams struct {
	Ctx     context.Context
	Queries db.Querier
}

// TakenDatesResult maps a photo, keyed by device serial and canonical path,
// to its EXIF capture date.
type TakenDatesResult struct {
	Dates map[DuplicatePhoto]time.Time
}

// TakenDates reads every capture date the photo scan has recorded (#2592).
// A photo missing from the map has no date, or has not been read yet.
func TakenDates(params TakenDatesParams) (TakenDatesResult, error) {
	rows, err := params.Queries.ListPhotoTakenAt(params.Ctx)
	if err != nil {
		return TakenDatesResult{}, fmt.Errorf("list capture dates: %w", err)
	}
	dates := make(map[DuplicatePhoto]time.Time, len(rows))
	for _, row := range rows {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		dates[key] = row.TakenAt.Time
	}
	return TakenDatesResult{Dates: dates}, nil
}

// ParseOrder reads the order query parameter, falling back to OrderDesc for
// anything unrecognized.
func ParseOrder(raw string) string {
	if raw == OrderAsc {
		return OrderAsc
	}
	return OrderDesc
}

// eachLibraryFile calls visit for every file ListPhotos considers, with
// DeviceSerial set: from params.Index when there is one, under its read lock,
// and from a recursive VFS listing otherwise.
func eachLibraryFile(params ListPhotosParams, visit func(vfs.FileInfo)) error {
	if params.Index != nil {
		var serials map[string]bool
		if params.Serial != "" {
			serials = map[string]bool{params.Serial: true}
		}
		params.Index.SearchEach("", serials, func(f indexutil.IndexedFile) bool {
			visit(vfs.FileInfo{
				Name: f.Name, Path: f.RelPath, Size: f.Size, ModTime: f.ModTime,
				MimeType: vfs.MimeTypeForName(f.Name), DeviceSerial: f.DeviceSerial,
			})
			return true
		})
		return nil
	}
	serialFilter := []string{}
	if params.Serial != "" {
		serialFilter = []string{params.Serial}
	}
	infos, err := vfs.ListDevices(vfs.ListDevicesParams{
		Ctx:      params.Ctx,
		Registry: params.Registry,
		Filter:   &vfs.ListFilter{Recursive: true, SerialFilter: serialFilter},
	})
	if err != nil {
		return err
	}
	for _, fi := range infos {
		if !fi.IsDir {
			fi.DeviceSerial = deviceSerial(fi)
			visit(fi)
		}
	}
	return nil
}

// deviceSerial is the device a listed file is on, read from the namespace that
// listed it, which every namespace reports, and from the file's own device
// fields otherwise.
func deviceSerial(fi vfs.FileInfo) string {
	if serial, ok := vfs.FilesNamespaceSerial(fi.Namespace); ok {
		return serial
	}
	return fi.DeviceSerial
}

// liveVideoKey keys a file by device and its path without the extension,
// lowercased, so a photo finds its Live Photo video whatever case either
// extension is spelled in.
func liveVideoKey(serial, p string) DuplicatePhoto {
	canonical := accessutil.Canonical(p)
	return DuplicatePhoto{DeviceSerial: serial, RelPath: strings.ToLower(strings.TrimSuffix(canonical, path.Ext(canonical)))}
}

// sortPhotos orders photos by sortBy and order, defaulting to newest-first by
// modification time — the fixed order ListPhotos used before #2509 — for a
// zero-value or unrecognized sortBy/order. SortTaken orders by TakenAt,
// standing in the modification time for a photo without one.
func sortPhotos(photos []PhotoSummary, sortBy, order string) {
	ascending := order == OrderAsc
	if sortBy == SortName {
		sort.Slice(photos, func(i, j int) bool {
			ni := strings.ToLower(photos[i].FileName)
			nj := strings.ToLower(photos[j].FileName)
			if ascending {
				return ni < nj
			}
			return ni > nj
		})
		return
	}
	key := func(p PhotoSummary) int64 { return p.MTime }
	switch sortBy {
	case SortTaken:
		key = func(p PhotoSummary) int64 {
			if p.TakenAt != 0 {
				return p.TakenAt
			}
			return p.MTime
		}
	case SortSize:
		key = func(p PhotoSummary) int64 { return p.Size }
	}
	sort.SliceStable(photos, func(i, j int) bool {
		if ascending {
			return key(photos[i]) < key(photos[j])
		}
		return key(photos[i]) > key(photos[j])
	})
}

// ListPhotos returns one page of the photo library, sorted by Sort and Order.
// The library is every image and every video but a Live Photo's companion,
// when IncludeVideos asks for them (#3428). The pictures a PowerPoint import copied into the folder beside its .qslide
// are the presentation's, and are left out, and so is whatever Folders keeps out. Query narrows the page to photos whose file name contains that text, and
// Total counts those matches. AddedSince narrows it the same way to the photos added since then.
//
// With an Index the library is read from memory, so paging through the grid
// no longer walks every device on every request (#2759); without one it is
// walked through the VFS.
func ListPhotos(params ListPhotosParams) (ListPhotosResult, error) {
	if params.Collection == visibilityutil.CollectionPrivate && !params.Visibility.Unlocked() {
		return ListPhotosResult{}, visibilityutil.ErrLocked
	}
	allPhotos, pending, err := sortedLibrary(params)
	if err != nil {
		return ListPhotosResult{}, err
	}

	total := len(allPhotos)
	page := []PhotoSummary{}
	if params.Offset < total {
		page = allPhotos[params.Offset:min(params.Offset+params.Limit, total)]
	}
	if !params.SkipDurations {
		fillDurations(params, page)
	}
	return ListPhotosResult{
		Photos:       page,
		Total:        total,
		Offset:       params.Offset,
		Limit:        params.Limit,
		PendingDates: pending,
	}, nil
}

// sortedLibrary is the whole library ListPhotos pages through, in the order
// it pages it: libraryItems narrowed by Keep, dated under SortTaken, sorted,
// and with each stack's members moved together when params.Stacks asks.
// PhotoTimeline counts the same list, so the months it reports and the pages
// ListPhotos returns can never disagree (#4494). pending is fillTakenDates'
// count of photos still undated.
func sortedLibrary(params ListPhotosParams) (photos []PhotoSummary, pending int, err error) {
	if photos, err = libraryItems(params, false); err != nil {
		return nil, 0, err
	}
	if params.Keep != nil {
		photos = slices.DeleteFunc(photos, func(p PhotoSummary) bool { return !params.Keep(p) })
	}
	if params.Sort == SortTaken && params.Queries != nil {
		if pending, err = fillTakenDates(params, photos); err != nil {
			return nil, 0, err
		}
	}
	sortPhotos(photos, params.Sort, params.Order)
	if params.Stacks {
		if photos, err = stackPhotos(params, photos); err != nil {
			return nil, 0, err
		}
	}
	return photos, pending, nil
}

// libraryItems is every photo, and every video when params.IncludeVideos asks
// for them, that ListPhotos lists, unsorted and unpaged: the files the caller
// can read and whose name matches params.Query, less a Live Photo's companion
// video and the pictures a presentation import copied out of a deck.
// withCompanions keeps a Live Photo's companion video too, as a video of its
// own: it is not listed, but it takes space all the same (#4189).
func libraryItems(params ListPhotosParams, withCompanions bool) ([]PhotoSummary, error) {
	// Every video is seen, to mark the photos that are Live Photos, and every
	// presentation, to leave out the pictures an import copied out of them: a
	// slide's diagrams and icons are not photos.
	liveVideos := map[DuplicatePhoto]bool{}
	livePhotos := map[DuplicatePhoto]bool{}
	slideMedia := map[DuplicatePhoto]bool{}
	var slides []DuplicatePhoto
	var candidates []PhotoSummary
	err := eachLibraryFile(params, func(fi vfs.FileInfo) {
		serial := fi.DeviceSerial
		isVideo := strings.HasPrefix(fi.MimeType, "video/")
		if isVideo {
			liveVideos[liveVideoKey(serial, fi.Path)] = true
		} else if canHaveLiveVideo(fi.Name) {
			livePhotos[liveVideoKey(serial, fi.Path)] = true
		}
		for _, dir := range pptxutil.MediaDirsOf(fi.Path) {
			slideMedia[DuplicatePhoto{DeviceSerial: serial, RelPath: dir}] = true
		}
		if strings.EqualFold(path.Ext(fi.Path), ".qslide") {
			slides = append(slides, DuplicatePhoto{DeviceSerial: serial, RelPath: fi.Path})
		}
		listed := strings.HasPrefix(fi.MimeType, "image/") || (isVideo && params.IncludeVideos)
		if !listed ||
			!params.Folders.Keeps(serial, fi.Path) ||
			!params.Access.Check(serial, fi.Path, accessutil.Read).Readable ||
			!params.Visibility.InCollection(params.Collection, serial, fi.Path) ||
			!NameMatches(fi.Name, params.Query) ||
			(!params.AddedSince.IsZero() && fi.ModTime.Before(params.AddedSince)) {
			return
		}
		candidates = append(candidates, PhotoSummary{
			RelPath:  fi.Path,
			FileName: fi.Name,
			Size:     fi.Size,
			MTime:    fi.ModTime.Unix(),
			Serial:   serial,
			IsVideo:  isVideo,
		})
	})
	if err != nil {
		return nil, err
	}
	motionPhotos, err := motionPhotoSet(params)
	if err != nil {
		return nil, err
	}
	projections, err := projectionsOf(params)
	if err != nil {
		return nil, err
	}
	adopted := adoptLegacyDocumentMedia(params.Ctx, params.Registry, slides)
	markerCache := map[DuplicatePhoto]bool{}
	// All three need every file seen first.
	var allPhotos []PhotoSummary
	for _, photo := range candidates {
		dir := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: path.Dir(photo.RelPath)}
		marked, checked := markerCache[dir]
		if !checked {
			if fsys, fsErr := vfs.FilesFS(params.Registry, photo.Serial); fsErr == nil {
				marked = IsDocumentMedia(params.Ctx, fsys, photo.RelPath)
			}
			markerCache[dir] = marked
		}
		if slideMedia[dir] || adopted[dir] || marked {
			continue
		}
		key := liveVideoKey(photo.Serial, photo.RelPath)
		if photo.IsVideo {
			// A Live Photo's video is part of its photo, not a clip of its own.
			if livePhotos[key] && !withCompanions {
				continue
			}
		} else {
			stored := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
			photo.HasLiveVideo = canHaveLiveVideo(photo.FileName) && (liveVideos[key] || motionPhotos[stored])
			photo.Projection = projections[stored]
		}
		allPhotos = append(allPhotos, photo)
	}
	return allPhotos, nil
}

// stackPhotos marks the stacks among photos and moves each one's members
// together, pick first (#4184).
func stackPhotos(params ListPhotosParams, photos []PhotoSummary) ([]PhotoSummary, error) {
	var signals map[DuplicatePhoto]StackMember
	if params.Queries != nil {
		stored, err := StackSignals(StackSignalsParams{Ctx: params.Ctx, Queries: params.Queries})
		if err != nil {
			return nil, err
		}
		signals = stored.Signals
	}
	key := func(p PhotoSummary) DuplicatePhoto {
		return DuplicatePhoto{DeviceSerial: p.Serial, RelPath: accessutil.Canonical(p.RelPath)}
	}
	var members []StackMember
	for _, photo := range photos {
		if photo.IsVideo {
			continue
		}
		member := signals[key(photo)]
		member.Photo = key(photo)
		members = append(members, member)
	}
	stacks := GroupStacks(GroupStacksParams{Members: members}).Stacks
	for i, photo := range photos {
		if info, ok := stacks[key(photo)]; ok {
			photos[i].StackID, photos[i].StackKind = info.ID, info.Kind
		}
	}
	return OrderStacks(photos, key, stacks), nil
}

// motionPhotoSet is every photo recorded as holding an embedded video, empty
// without Queries.
func motionPhotoSet(params ListPhotosParams) (map[DuplicatePhoto]bool, error) {
	if params.Queries == nil {
		return nil, nil
	}
	rows, err := params.Queries.ListMotionPhotos(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("list motion photos: %w", err)
	}
	set := make(map[DuplicatePhoto]bool, len(rows))
	for _, row := range rows {
		set[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = true
	}
	return set, nil
}

// projectionsOf is the projection of every photo recorded as a panorama or
// a 360 photo, empty without Queries.
func projectionsOf(params ListPhotosParams) (map[DuplicatePhoto]string, error) {
	if params.Queries == nil {
		return nil, nil
	}
	rows, err := params.Queries.ListProjectedPhotos(params.Ctx)
	if err != nil {
		return nil, fmt.Errorf("list projected photos: %w", err)
	}
	kinds := make(map[DuplicatePhoto]string, len(rows))
	for _, row := range rows {
		kinds[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = row.Projection
	}
	return kinds, nil
}

// adoptLegacyDocumentMedia marks the old <stem>_media directories still
// referenced by presentations imported before durable ownership markers.
// References, unlike the deck's current path or name, survive a rename or
// move. A malformed deck or a marker write failure does not break Photos; the
// old name correlation remains as a fallback, and a later listing retries.
func adoptLegacyDocumentMedia(ctx context.Context, registry vfs.Registry, slides []DuplicatePhoto) map[DuplicatePhoto]bool {
	adopted := map[DuplicatePhoto]bool{}
	for _, slide := range slides {
		fsys, err := vfs.FilesFS(registry, slide.DeviceSerial)
		if err != nil {
			continue
		}
		source, err := fsys.Open(ctx, slide.RelPath)
		if err != nil {
			continue
		}
		title, references, readErr := pptxutil.ImageSources(source)
		source.Close()
		if readErr != nil {
			continue
		}
		for _, reference := range references {
			cleaned := path.Clean(strings.TrimLeft(strings.TrimSpace(reference), "/"))
			if cleaned == "." || cleaned == ".." || strings.HasPrefix(cleaned, "../") ||
				strings.HasPrefix(cleaned, "asset:") || strings.HasPrefix(cleaned, "part:") {
				continue
			}
			dir := path.Dir(cleaned)
			if title == "" || !strings.EqualFold(path.Base(dir), title+"_media") {
				continue
			}
			if info, statErr := fsys.Stat(ctx, cleaned); statErr != nil || info.IsDir {
				continue
			}
			key := DuplicatePhoto{DeviceSerial: slide.DeviceSerial, RelPath: dir}
			adopted[key] = true
			if err := MarkDocumentMedia(ctx, fsys, dir); err != nil {
				log.Printf("quark: photos: could not adopt document media %q (serial=%q): %v", dir, slide.DeviceSerial, err)
			}
		}
	}
	return adopted
}

// legacyDocumentSlides finds presentations for the duplicates path, which
// normally reads only hash rows and would otherwise never trigger adoption.
func legacyDocumentSlides(ctx context.Context, registry vfs.Registry) []DuplicatePhoto {
	infos, err := vfs.ListDevices(vfs.ListDevicesParams{
		Ctx: ctx, Registry: registry, Filter: &vfs.ListFilter{Recursive: true},
	})
	if err != nil {
		return nil
	}
	var slides []DuplicatePhoto
	for _, info := range infos {
		if !info.IsDir && strings.EqualFold(path.Ext(info.Path), ".qslide") {
			slides = append(slides, DuplicatePhoto{DeviceSerial: deviceSerial(info), RelPath: info.Path})
		}
	}
	return slides
}

// takenDatesPerList caps the EXIF headers one SortTaken listing reads, so a
// library copied in all at once is dated over a few listings rather than
// holding up the first one.
var takenDatesPerList = 200

// fillTakenDates sets TakenAt on every photo whose capture date is known, and
// reads the EXIF of up to takenDatesPerList photos never read before, newest
// first, recording what it finds (#3356). Until now a photo was dated only
// when its thumbnail rendered or the startup backfill reached it, so a fresh
// upload listed under its upload date. It returns how many photos are left
// unread. A photo that cannot be read is logged and not counted: the next
// listing tries it again, but a client waiting on the count never waits on a
// file that will not open.
func fillTakenDates(params ListPhotosParams, photos []PhotoSummary) (int, error) {
	taken, err := TakenDates(TakenDatesParams{Ctx: params.Ctx, Queries: params.Queries})
	if err != nil {
		return 0, err
	}
	states, err := params.Queries.ListPhotoHashStates(params.Ctx)
	if err != nil {
		return 0, fmt.Errorf("list photo hashes: %w", err)
	}
	stored := make(map[DuplicatePhoto]bool, len(states))
	checked := make(map[DuplicatePhoto]bool, len(states))
	for _, row := range states {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		stored[key] = true
		checked[key] = row.TakenChecked
	}

	var unread []int
	for i, photo := range photos {
		// A video has no EXIF to read; it sorts by its date added.
		if photo.IsVideo {
			continue
		}
		key := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
		if t, ok := taken.Dates[key]; ok {
			photos[i].TakenAt = t.Unix()
		} else if !checked[key] && !storageutil.IsTrashPath(key.RelPath) {
			unread = append(unread, i)
		}
	}
	// The newest are the likeliest to be what was just uploaded.
	sort.SliceStable(unread, func(a, b int) bool { return photos[unread[a]].MTime > photos[unread[b]].MTime })

	for n, i := range unread {
		if n == takenDatesPerList {
			return len(unread) - n, nil
		}
		if err := params.Ctx.Err(); err != nil {
			return 0, err
		}
		key := DuplicatePhoto{DeviceSerial: photos[i].Serial, RelPath: accessutil.Canonical(photos[i].RelPath)}
		at, err := recordTakenAt(params, key, stored[key])
		if err != nil {
			log.Printf("[photos] read capture date of %q (serial=%q): %v", key.RelPath, key.DeviceSerial, err)
			continue
		}
		if at.Valid {
			photos[i].TakenAt = at.Time.Unix()
		}
	}
	return 0, nil
}

// recordTakenAt reads one photo's capture date and GPS position through its
// device's namespace and stores them, on the photo's row when it has one and
// on a new row of its own otherwise. A new row holds no hashes; BackfillHashes fills them in, as
// it does for any photo missing them, and so too when a thumbnail stored this
// photo's hashes between the listing's read of the rows and this write.
func recordTakenAt(params ListPhotosParams, photo DuplicatePhoto, stored bool) (sql.NullTime, error) {
	fsys, err := vfs.FilesFS(params.Registry, photo.DeviceSerial)
	if err != nil {
		return sql.NullTime{}, err
	}
	f, err := fsys.Open(params.Ctx, photo.RelPath)
	if err != nil {
		return sql.NullTime{}, err
	}
	defer f.Close()
	facts, err := readExifFacts(f, photo.RelPath)
	if err != nil {
		return sql.NullTime{}, err
	}
	if stored {
		err = params.Queries.SetPhotoTakenAt(params.Ctx, facts.setParams(photo))
	} else {
		err = params.Queries.UpsertPhotoHash(params.Ctx, db.UpsertPhotoHashParams{
			DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
			TakenAt: facts.takenAt, Latitude: facts.latitude, Longitude: facts.longitude,
			TakenChecked: true, Projection: sql.NullString{String: facts.projection, Valid: true},
		})
	}
	if err != nil {
		return sql.NullTime{}, fmt.Errorf("store capture date: %w", err)
	}
	return facts.takenAt, nil
}

// fillDurations sets DurationMs on every video in page, read from its headers
// through its device's namespace. Only the page is probed, so a listing costs
// a few header reads per video it returns rather than one per video in the
// library. A video that cannot be read is logged and keeps a zero duration:
// it is still listed, and the viewer reports why it will not play.
func fillDurations(params ListPhotosParams, page []PhotoSummary) {
	for i, item := range page {
		if !item.IsVideo || params.Ctx.Err() != nil {
			continue
		}
		duration, err := probeDuration(params, item)
		if err != nil {
			log.Printf("[photos] read duration of %q (serial=%q): %v", item.RelPath, item.Serial, err)
			continue
		}
		page[i].DurationMs = duration.Milliseconds()
	}
}

// probeDuration reads one video's length from its headers.
func probeDuration(params ListPhotosParams, item PhotoSummary) (time.Duration, error) {
	fsys, err := vfs.FilesFS(params.Registry, item.Serial)
	if err != nil {
		return 0, err
	}
	src, err := videoutil.OpenSource(params.Ctx, videoutil.OpenSourceParams{FS: fsys, Path: item.RelPath})
	if err != nil {
		return 0, err
	}
	defer src.Close()
	info, err := videoutil.ProbeSource(params.Ctx, src)
	if err != nil {
		return 0, err
	}
	return info.Duration, nil
}
