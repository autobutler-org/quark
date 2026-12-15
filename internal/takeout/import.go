package takeout

// cspell:ignore foto fotos

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log"
	"path"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// yearFolder matches the folders Takeout sorts every photo into by year,
// "Photos from 2019", in the languages a Takeout is most often in.
var yearFolder = regexp.MustCompile(`(?i)^(photos from|fotos von|photos de|fotos de|foto del) \d{4}$`)

// maxNameTries bounds the "name (2).jpg" spellings tried for a photo whose
// name is already taken in its folder.
const maxNameTries = 1000

// newImportRun opens the job's archives, refusing any the account can no
// longer read.
func newImportRun(params ImportParams) (*importRun, error) {
	fsys, err := vfs.FilesFS(params.Registry, params.Job.Serial)
	if err != nil {
		return nil, err
	}
	run := &importRun{
		params:      params,
		fsys:        fsys,
		sidecars:    map[string]map[string]*zip.File{},
		albumTitles: map[string]string{},
		madeFolders: map[string]bool{},
	}
	for _, p := range params.Job.Archives {
		if !params.Access.Check(params.Job.Serial, p, accessutil.Read).Readable {
			run.close()
			return nil, ErrArchiveNotFound
		}
		opened, err := openZip(params.Ctx, fsys, p)
		if err != nil {
			run.close()
			return nil, err
		}
		run.archives = append(run.archives, opened)
	}
	return run, nil
}

// openZip opens one archive for random access through the file's ReaderAt:
// only its directory is read here.
func openZip(ctx context.Context, fsys vfs.VFS, p string) (openedZip, error) {
	f, err := fsys.Open(ctx, p)
	if errors.Is(err, vfs.ErrNotFound) {
		return openedZip{}, fmt.Errorf("%w: %s", ErrArchiveNotFound, p)
	}
	if err != nil {
		return openedZip{}, fmt.Errorf("open %s: %w", p, err)
	}
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		f.Close()
		return openedZip{}, fmt.Errorf("size %s: %w", p, err)
	}
	// ErrInsecurePath comes with a usable reader; scan skips the names that
	// climb out.
	reader, err := zip.NewReader(f, size)
	if err != nil && !errors.Is(err, zip.ErrInsecurePath) {
		f.Close()
		return openedZip{}, fmt.Errorf("%s is not a readable zip archive: %w", path.Base(p), err)
	}
	return openedZip{path: p, file: f, zip: reader}, nil
}

// close closes every archive opened.
func (r *importRun) close() {
	for _, a := range r.archives {
		a.file.Close()
	}
}

// scan lists the photos, videos, sidecars and album metadata of every
// archive, then reads each album's title and each photo's sidecar date.
func (r *importRun) scan() error {
	metadata := map[string]*zip.File{}
	for _, a := range r.archives {
		for _, f := range a.zip.File {
			name := path.Clean(f.Name)
			if f.FileInfo().IsDir() || strings.HasSuffix(f.Name, "/") ||
				path.IsAbs(name) || name == ".." || strings.HasPrefix(name, "../") {
				continue
			}
			dir, base := path.Dir(name), path.Base(name)
			switch {
			case isJSON(base) && isAlbumMetadata(base):
				if metadata[dir] == nil {
					metadata[dir] = f
				}
			case isJSON(base):
				if r.sidecars[dir] == nil {
					r.sidecars[dir] = map[string]*zip.File{}
				}
				if r.sidecars[dir][base] == nil {
					r.sidecars[dir][base] = f
				}
			case isMedia(base):
				r.media = append(r.media, &mediaEntry{file: f, dir: dir, name: base})
				r.total += 2 * int64(f.UncompressedSize64)
			}
		}
	}
	for dir, f := range metadata {
		if title := readZipJSON(f, readAlbumTitle); title != "" {
			r.albumTitles[dir] = title
		}
	}
	indexes := map[string]sidecarIndex{}
	for _, m := range r.media {
		if err := r.params.Ctx.Err(); err != nil {
			return err
		}
		idx, ok := indexes[m.dir]
		if !ok {
			names := make([]string, 0, len(r.sidecars[m.dir]))
			for name := range r.sidecars[m.dir] {
				names = append(names, name)
			}
			// Sorted, so which of two sidecars claiming one name wins does
			// not depend on map order.
			sort.Strings(names)
			idx = newSidecarIndex(names)
			indexes[m.dir] = idx
		}
		if sidecar := idx.find(m.name); sidecar != "" {
			m.takenAt = readZipJSON(r.sidecars[m.dir][sidecar], readSidecar)
		}
	}
	return nil
}

// readZipJSON opens a small JSON entry and hands it to read. An entry that
// will not open reads as read's zero value.
func readZipJSON[T any](f *zip.File, read func(io.Reader) T) T {
	rc, err := f.Open()
	if err != nil {
		var zero T
		return zero
	}
	defer rc.Close()
	return read(rc)
}

// isMedia reports whether name is a photo or a video, by the MIME type every
// listing judges it by.
func isMedia(name string) bool {
	mime := vfs.MimeTypeForName(name)
	return strings.HasPrefix(mime, "image/") || strings.HasPrefix(mime, "video/")
}

// isVideo reports whether name is a video.
func isVideo(name string) bool {
	return strings.HasPrefix(vfs.MimeTypeForName(name), "video/")
}

// hash streams every photo and video once through SHA-256 and groups the ones
// with the same content, which Takeout repeats in a year folder and in each
// album listing it. An entry that cannot be read is skipped.
func (r *importRun) hash() error {
	byHash := map[string]*photo{}
	for _, m := range r.media {
		if err := r.params.Ctx.Err(); err != nil {
			return err
		}
		sum, err := hashEntry(r.params.Ctx, m.file)
		if err != nil {
			if ctxErr := r.params.Ctx.Err(); ctxErr != nil {
				return ctxErr
			}
			log.Printf("[takeout] read %s/%s: %v", m.dir, m.name, err)
			r.skip(m, ReasonUnreadable)
			r.advance(2 * int64(m.file.UncompressedSize64))
			continue
		}
		m.hash = sum
		p := byHash[sum]
		if p == nil {
			p = &photo{hash: sum}
			byHash[sum] = p
			r.photos = append(r.photos, p)
		}
		p.entries = append(p.entries, m)
		r.advance(int64(m.file.UncompressedSize64))
	}
	return nil
}

// hashEntry is the SHA-256 of one entry's content, read as a stream.
func hashEntry(ctx context.Context, f *zip.File) (string, error) {
	rc, err := f.Open()
	if err != nil {
		return "", err
	}
	defer rc.Close()
	h := sha256.New()
	if _, err := io.Copy(h, contextReader{ctx: ctx, r: rc}); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// store stores each distinct photo once, unless it was in the trash or the
// Quark already holds it, and adds it to every album listing it.
func (r *importRun) store() error {
	ctx := r.params.Ctx
	if err := r.mkdir(r.params.Job.RelPath); err != nil {
		return err
	}
	exists := photos.ExistsIn(ctx, r.params.Registry)
	for _, p := range r.photos {
		if err := ctx.Err(); err != nil {
			return err
		}
		entries := make([]*mediaEntry, 0, len(p.entries))
		for _, e := range p.entries {
			if kindOf(e.dir) != folderTrash {
				entries = append(entries, e)
			}
		}
		home := homeEntry(entries)
		if home == nil {
			r.skip(p.entries[0], ReasonInTrash)
			r.advance(int64(p.entries[0].file.UncompressedSize64))
			continue
		}

		location, found, err := photos.FindByContentHash(photos.FindByContentHashParams{
			Ctx: ctx, Queries: r.params.Queries, Hash: p.hash, Access: r.params.Access, Exists: exists,
		})
		if err != nil {
			return err
		}
		if found {
			r.skip(home, ReasonAlreadyHere)
		} else {
			location, err = r.write(home, takenAt(entries, home))
			if err != nil {
				if ctxErr := ctx.Err(); ctxErr != nil {
					return ctxErr
				}
				log.Printf("[takeout] store %s/%s: %v", home.dir, home.name, err)
				r.skip(home, ReasonNotSaved)
				r.advance(int64(home.file.UncompressedSize64))
				continue
			}
			r.result.Imported++
		}
		if err := r.addToAlbums(entries, location); err != nil {
			return err
		}
		r.advance(int64(home.file.UncompressedSize64))
	}
	r.report(1)
	return nil
}

// homeEntry is the copy of a photo that decides where it is stored: the one
// in a year folder when there is one, since that is where Takeout keeps every
// photo, and otherwise the first album's. Nil when every copy was in the
// trash.
func homeEntry(entries []*mediaEntry) *mediaEntry {
	for _, e := range entries {
		if kindOf(e.dir) == folderPlain {
			return e
		}
	}
	if len(entries) == 0 {
		return nil
	}
	return entries[0]
}

// takenAt is the capture date a photo's sidecars give, its home copy's first.
func takenAt(entries []*mediaEntry, home *mediaEntry) time.Time {
	if !home.takenAt.IsZero() {
		return home.takenAt
	}
	for _, e := range entries {
		if !e.takenAt.IsZero() {
			return e.takenAt
		}
	}
	return time.Time{}
}

// kindOf says what an export folder is by its name.
func kindOf(dir string) folderKind {
	name := path.Base(dir)
	switch {
	case strings.EqualFold(name, "Trash") || strings.EqualFold(name, "Bin"):
		return folderTrash
	case dir == "." || yearFolder.MatchString(name) || strings.EqualFold(name, "Archive") ||
		storeFolder(dir) == "":
		return folderPlain
	}
	return folderAlbum
}

// storeFolder is the folder, inside the import folder, that a photo from the
// export folder dir is stored in: one named after it, or the import folder
// itself ("") for a photo at the top of the export.
func storeFolder(dir string) string {
	name := path.Base(dir)
	if dir == "." || strings.EqualFold(name, "Takeout") || strings.EqualFold(name, FolderName) {
		return ""
	}
	return name
}

// write stores one photo under the import folder, in a folder named after the
// export folder it came from, and dates it: the file's modification time and,
// for a photo, its pinned capture date. It records the photo's hashes so a
// later import finds it, records it as imported for the account's To-Do, and
// announces the new file.
func (r *importRun) write(e *mediaEntry, taken time.Time) (photos.DuplicatePhoto, error) {
	ctx := r.params.Ctx
	serial := r.params.Job.Serial
	folder := r.params.Job.RelPath
	if sub := storeFolder(e.dir); sub != "" {
		folder = path.Join(folder, sub)
	}
	if err := r.mkdir(folder); err != nil {
		return photos.DuplicatePhoto{}, err
	}
	if r.params.IOSemaphore != nil {
		if !r.params.IOSemaphore.AcquireDefault(ctx) {
			return photos.DuplicatePhoto{}, fmt.Errorf("IO semaphore timeout storing %s", e.name)
		}
		defer r.params.IOSemaphore.Release()
	}
	target, err := r.writeFree(folder, e)
	if err != nil {
		return photos.DuplicatePhoto{}, err
	}
	if !taken.IsZero() {
		if setter, ok := r.fsys.(vfs.TimeSetter); ok {
			if err := setter.SetModTime(ctx, target, taken); err != nil {
				log.Printf("[takeout] date %s: %v", target, err)
			}
		}
	}
	r.storeHashes(target, taken, isVideo(e.name))
	// A photo the import stored is one the account has not looked at yet, so
	// it goes in their To-Do (#978). A failure is logged: the photo is stored
	// either way.
	if err := r.params.Queries.AddPhotoImport(ctx, db.AddPhotoImportParams{
		UserID: r.params.Access.Principal().UserID, DeviceSerial: serial, RelPath: accessutil.Canonical(target),
	}); err != nil {
		log.Printf("[takeout] record %s as imported: %v", target, err)
	}
	if r.params.EventBus != nil {
		r.params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: target, DeviceSerial: serial})
	}
	return photos.DuplicatePhoto{DeviceSerial: serial, RelPath: target}, nil
}

// writeFree streams an entry into folder under its own name, or under
// "name (2).jpg" and so on when that is taken, and returns where it went.
func (r *importRun) writeFree(folder string, e *mediaEntry) (string, error) {
	ext := path.Ext(e.name)
	stem := strings.TrimSuffix(e.name, ext)
	for n := 1; n <= maxNameTries; n++ {
		name := e.name
		if n > 1 {
			name = fmt.Sprintf("%s (%d)%s", stem, n, ext)
		}
		target := path.Join(folder, name)
		rc, err := e.file.Open()
		if err != nil {
			return "", err
		}
		err = r.fsys.Write(r.params.Ctx, target, contextReader{ctx: r.params.Ctx, r: rc}, vfs.WriteOptions{IfNoneMatch: "*"})
		rc.Close()
		if errors.Is(err, vfs.ErrConflict) {
			continue
		}
		return target, err
	}
	return "", fmt.Errorf("no free name for %s in %s", e.name, folder)
}

// storeHashes records a stored photo's content hash, so the next import finds
// it, and pins the sidecar's capture date over the EXIF's. A video is sorted
// by its modification time, so it needs no pin. A failure is logged: the photo
// is stored either way.
func (r *importRun) storeHashes(target string, taken time.Time, video bool) {
	ctx := r.params.Ctx
	serial := r.params.Job.Serial
	f, err := r.fsys.Open(ctx, target)
	if err != nil {
		log.Printf("[takeout] reopen %s: %v", target, err)
		return
	}
	defer f.Close()
	if _, err := photos.StorePhotoHashes(photos.StorePhotoHashesParams{
		Ctx: ctx, Queries: r.params.Queries, Serial: serial, RelPath: target, Source: f,
	}); err != nil {
		log.Printf("[takeout] hash %s: %v", target, err)
	}
	if taken.IsZero() || video {
		return
	}
	if err := r.params.Queries.PinPhotoTakenAt(ctx, db.PinPhotoTakenAtParams{
		DeviceSerial: serial, RelPath: accessutil.Canonical(target), TakenAt: sql.NullTime{Time: taken, Valid: true},
	}); err != nil {
		log.Printf("[takeout] pin the capture date of %s: %v", target, err)
	}
}

// mkdir makes a folder once per run and announces it.
func (r *importRun) mkdir(folder string) error {
	if r.madeFolders[folder] {
		return nil
	}
	_, statErr := r.fsys.Stat(r.params.Ctx, folder)
	if err := r.fsys.MkdirAll(r.params.Ctx, folder); err != nil {
		return fmt.Errorf("make %s: %w", folder, err)
	}
	r.madeFolders[folder] = true
	if errors.Is(statErr, vfs.ErrNotFound) && r.params.EventBus != nil {
		r.params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: folder, DeviceSerial: r.params.Job.Serial})
	}
	return nil
}

// addToAlbums puts a photo into the album of every album folder listing it.
func (r *importRun) addToAlbums(entries []*mediaEntry, location photos.DuplicatePhoto) error {
	ctx := r.params.Ctx
	added := map[int64]bool{}
	for _, e := range entries {
		if kindOf(e.dir) != folderAlbum {
			continue
		}
		album, ok, err := r.album(e.dir)
		if err != nil {
			return err
		}
		if !ok || added[album.ID] {
			continue
		}
		added[album.ID] = true
		relPath := accessutil.Canonical(location.RelPath)
		if _, err := r.params.Queries.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{
			AlbumID: album.ID, DeviceSerial: location.DeviceSerial, RelPath: relPath,
		}); err != nil {
			return fmt.Errorf("add %s to album %q: %w", relPath, album.Name, err)
		}
		if album.AutoAdd.Valid {
			if err := albums.Restore(albums.ExclusionParams{
				Ctx: ctx, Queries: r.params.Queries, AlbumID: album.ID,
				DeviceSerial: location.DeviceSerial, RelPath: relPath,
			}); err != nil {
				return err
			}
		}
	}
	return nil
}

// album is the account's top-level album for an export folder: the one of
// that name, or a new one. ok is false for a name a smart album or a
// collection holds, which photos cannot be picked into; that is reported in
// the summary once.
func (r *importRun) album(dir string) (db.PhotoAlbum, bool, error) {
	ctx := r.params.Ctx
	userID := r.params.Access.Principal().UserID
	if r.albums == nil {
		rows, err := r.params.Queries.ListRootAlbums(ctx, userID)
		if err != nil {
			return db.PhotoAlbum{}, false, fmt.Errorf("list albums: %w", err)
		}
		r.albums = map[string]db.PhotoAlbum{}
		for _, a := range rows {
			r.albums[strings.ToLower(a.Name)] = a
		}
	}
	name := albumName(dir, r.albumTitles[dir])
	if existing, ok := r.albums[strings.ToLower(name)]; ok {
		return existing, !existing.Rules.Valid && !existing.SmartType.Valid, nil
	}
	created, err := albums.CreateAlbum(ctx, albums.CreateAlbumParams{
		Queries: r.params.Queries, UserID: userID, Name: name,
	})
	if err != nil {
		return db.PhotoAlbum{}, false, fmt.Errorf("create album %q: %w", name, err)
	}
	r.albums[strings.ToLower(name)] = created.Album
	r.result.AlbumsCreated++
	return created.Album, true, nil
}

// albumName is the name an album folder's album takes: the title its
// metadata gives, else the folder's own name. An album name cannot hold a
// slash, so one becomes a dash.
func albumName(dir, title string) string {
	name := title
	if name == "" {
		name = path.Base(dir)
	}
	return strings.ReplaceAll(name, "/", "-")
}

// skip records an item that was not stored.
func (r *importRun) skip(e *mediaEntry, reason string) {
	r.result.Skipped = append(r.result.Skipped, Skip{Name: e.name, Folder: path.Base(e.dir), Reason: reason})
}

// advance counts n bytes done and reports progress.
func (r *importRun) advance(n int64) {
	r.done += n
	if r.total > 0 {
		r.report(min(float64(r.done)/float64(r.total), 1))
	}
}

// report hands progress to the job, when there is one to tell.
func (r *importRun) report(fraction float64) {
	if r.params.Report != nil {
		r.params.Report(fraction)
	}
}

// writeSummary writes [SummaryName] into the import folder, replacing the one
// an earlier run left. Its size is bounded by [MaxListedSkips], not by the
// export, so it is built in memory.
func (r *importRun) writeSummary() error {
	var b strings.Builder
	res := r.result
	names := make([]string, len(r.params.Job.Archives))
	for i, a := range r.params.Job.Archives {
		names[i] = path.Base(a)
	}
	fmt.Fprintf(&b, "Google Photos import, finished %s\n", time.Now().UTC().Format("2006-01-02 15:04 UTC"))
	fmt.Fprintf(&b, "From: %s\n\n", strings.Join(names, ", "))
	fmt.Fprintf(&b, "Photos and videos imported: %d\n", res.Imported)
	fmt.Fprintf(&b, "Albums created: %d\n", res.AlbumsCreated)
	fmt.Fprintf(&b, "Items skipped: %d\n", len(res.Skipped))

	counts := map[string]int{}
	var reasons []string
	for _, s := range res.Skipped {
		if counts[s.Reason] == 0 {
			reasons = append(reasons, s.Reason)
		}
		counts[s.Reason]++
	}
	for _, reason := range reasons {
		fmt.Fprintf(&b, "  %s: %d\n", reason, counts[reason])
	}
	smart := r.smartAlbumNames()
	if len(smart) > 0 {
		fmt.Fprintf(&b, "\nAlbums not filled: %s %s\n", strings.Join(smart, ", "), ReasonSmartAlbum)
	}
	if len(res.Skipped) > 0 {
		b.WriteString("\nSkipped items:\n")
		for i, s := range res.Skipped {
			if i == MaxListedSkips {
				fmt.Fprintf(&b, "...and %d more\n", len(res.Skipped)-i)
				break
			}
			fmt.Fprintf(&b, "%s (in %s): %s\n", s.Name, s.Folder, s.Reason)
		}
	}

	target := path.Join(r.params.Job.RelPath, SummaryName)
	if err := r.fsys.Write(r.params.Ctx, target, strings.NewReader(b.String()), vfs.WriteOptions{}); err != nil {
		return fmt.Errorf("write the summary: %w", err)
	}
	if r.params.EventBus != nil {
		r.params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: target, DeviceSerial: r.params.Job.Serial})
	}
	return nil
}

// smartAlbumNames are the album folders whose name a smart album or a
// collection already held, sorted.
func (r *importRun) smartAlbumNames() []string {
	seen := map[string]bool{}
	var names []string
	for _, m := range r.media {
		if kindOf(m.dir) != folderAlbum {
			continue
		}
		name := albumName(m.dir, r.albumTitles[m.dir])
		a, ok := r.albums[strings.ToLower(name)]
		if !ok || seen[name] || (!a.Rules.Valid && !a.SmartType.Valid) {
			continue
		}
		seen[name] = true
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}
