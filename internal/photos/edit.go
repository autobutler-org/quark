package photos

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"log/slog"
	"math"
	"net/http"
	"path"
	"slices"
	"strings"
	"time"
)

func cleanPath(p string) (string, error) {
	return sidecarutil.CleanPath(p, ErrInvalidPath)
}

// names reports whether a file at p, by its extension, is in this format.
func (f format) names(p string) bool {
	return slices.Contains(f.exts, strings.ToLower(path.Ext(p)))
}

// sniff tells the format of the edited content from its first bytes, without
// consuming them.
func sniff(content *bufio.Reader) (format, error) {
	head, err := content.Peek(sniffLen)
	if err != nil && !errors.Is(err, io.EOF) {
		return format{}, err
	}
	mime := http.DetectContentType(head)
	for _, f := range formats {
		if f.mime == mime {
			return f, nil
		}
	}
	return format{}, ErrUnsupportedFormat
}

// statEditPhoto is nil for a file at p, and ErrNotFound for a folder or nothing.
func statEditPhoto(ctx context.Context, fsys vfs.VFS, p string) error {
	info, err := fsys.Stat(ctx, p)
	if err != nil {
		return notFound(err)
	}
	if info.IsDir {
		return ErrNotFound
	}
	return nil
}

func notFound(err error) error {
	return sidecarutil.NotFound(err, ErrNotFound)
}

// publishChanged tells open clients, the indexes and the backup mirror that
// the file at p has new content.
func publishChanged(bus *eventbus.Bus, serial, p string) {
	if bus != nil {
		bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: p, DeviceSerial: serial})
	}
}

var (
	// ErrNotFound is a photo that does not exist, or is a folder.
	ErrNotFound error = serverutil.NewHttpError(http.StatusNotFound, "photo not found")
	// ErrNoOriginal is a revert of a photo that has no kept original: it was
	// never saved over, or was reverted already.
	ErrNoOriginal error = serverutil.NewHttpError(http.StatusConflict, "photo has no original to revert to")
	// ErrInvalidPath is a path that is empty, or inside Quark's own
	// bookkeeping (the trash, a version store, the originals folder).
	ErrInvalidPath error = serverutil.NewHttpError(http.StatusBadRequest, "invalid photo path")
	// ErrUnsupportedFormat is edited content that is not an image in a format
	// the Quark can name: JPEG, PNG, WebP, GIF or BMP.
	ErrUnsupportedFormat error = serverutil.NewHttpError(http.StatusUnsupportedMediaType, "the edited photo is not a supported image")
	// ErrFormatMismatch is a save over a photo with content in another format.
	// The photo keeps its name, so a JPEG cannot take the place of a HEIC;
	// SaveCopy can hold it instead.
	ErrFormatMismatch error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "the edited photo is not in the photo's own format")
	// ErrNoFreeName is a copy that found every name it tried taken.
	ErrNoFreeName error = serverutil.NewHttpError(http.StatusConflict, "no free name for the edited copy")
)

// EditStore serializes the work on each photo's kept original. One EditStore serves
// the whole server, from server.Deps.
type EditStore struct {
	sidecar *sidecarutil.Manager
}

// NewEditStore returns an empty EditStore. It starts nothing; Watch does.
func NewEditStore() *EditStore {
	return &EditStore{
		sidecar: sidecarutil.NewManager(sidecarutil.ManagerConfig{
			DirName:       storageutil.OriginalsDirName,
			Subscriber:    "photo-edits",
			LogPrefix:     "photo edits",
			SidecarIsFile: true,
			Companions:    []string{instructionsSuffix},
		}),
	}
}

// OriginalPath is where the photo at p keeps its original once an edit has
// been saved over it. It says nothing about whether one is kept; Original does.
func OriginalPath(p string) string {
	return sidecarutil.SidecarPath(storageutil.OriginalsDirName, p)
}

// instructionsSuffix names the file beside a kept original that holds the
// edit saved over it as instructions: ".quark-originals/<name>.json".
const instructionsSuffix = ".json"

// maxInstructionsBytes bounds what is read of an instructions file. The
// Quark writes it from a request bounded by maxMarkupRequestBytes; this only
// stops a file someone else put there from being read whole.
const maxInstructionsBytes = 32 << 20

// InstructionsPath is where the photo at p keeps the edit saved over it as
// instructions, beside its kept original (#4644).
func InstructionsPath(p string) string {
	return OriginalPath(p) + instructionsSuffix
}

// EditInstructions is a saved edit kept as the instructions that drew it, so
// an editor can reopen it and the Quark can render it again from the kept
// original (#4644). Markup and light and color adjustments are kept this way
// so far; another editor's settings join as a field of their own.
//
// It holds only while the photo is exactly what that save wrote: Photo is
// the photo's size and modified time just after it, and anything else that
// writes the photo leaves the instructions describing a file that is no
// longer there, which reading them reports as none.
type EditInstructions struct {
	// Photo is the photo as the save that wrote these left it.
	Photo InstructionsPhoto `json:"photo"`
	// Markup is the marks drawn over the kept original.
	Markup *Markup `json:"markup,omitempty"`
	// Adjustments are the light and color adjustments rendered from the kept
	// original (#4656), which Copy edits copies onto other photos.
	Adjustments *Adjustments `json:"adjustments,omitempty"`
	// RawDevelop is the non-destructive RAW development recipe kept beside a
	// camera RAW photo (#4208). The RAW file itself is never modified.
	RawDevelop *RawDevelopRecipe `json:"rawDevelop,omitempty"`
}

// InstructionsPhoto is a photo's size and modified time.
type InstructionsPhoto struct {
	Size    int64     `json:"size"`
	ModTime time.Time `json:"modTime"`
}

// InstructionsParams reads the edit kept as instructions on a photo.
type InstructionsParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Path is the photo's path on FS.
	Path string
}

// InstructionsResult is the edit kept as instructions on a photo.
type InstructionsResult struct {
	// Instructions is the edit, nil when the photo carries none: it was never
	// saved over by an editor that keeps them, was saved over or changed since
	// by anything else, or was reverted.
	Instructions *EditInstructions
	// Original is the kept original the instructions are drawn over, set
	// with Instructions.
	Original string
}

// Instructions reads the edit kept as instructions on the photo at Path. A
// photo with none, or whose instructions no longer describe it, is an empty
// result and no error.
func (s *EditStore) Instructions(params InstructionsParams) (InstructionsResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return InstructionsResult{}, err
	}
	ctx, fsys := params.Ctx, params.FS
	if err := statEditPhoto(ctx, fsys, p); err != nil {
		return InstructionsResult{}, err
	}
	unlock := s.sidecar.Lock(p)
	defer unlock()
	return readInstructions(ctx, fsys, p)
}

// readInstructions is Instructions with the photo's lock held.
func readInstructions(ctx context.Context, fsys vfs.VFS, p string) (InstructionsResult, error) {
	f, err := fsys.Open(ctx, InstructionsPath(p))
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return InstructionsResult{}, nil
	}
	if err != nil {
		return InstructionsResult{}, err
	}
	var kept EditInstructions
	err = json.NewDecoder(io.LimitReader(f, maxInstructionsBytes)).Decode(&kept)
	_ = f.Close()
	if err != nil {
		slog.Warn("photo edits: unreadable edit instructions", "path", InstructionsPath(p), "err", err)
		return InstructionsResult{}, nil
	}
	photo, err := fsys.Stat(ctx, p)
	if err != nil {
		return InstructionsResult{}, notFound(err)
	}
	if photo.Size != kept.Photo.Size || !photo.ModTime.Equal(kept.Photo.ModTime) {
		return InstructionsResult{}, nil
	}
	original := OriginalPath(p)
	if info, err := fsys.Stat(ctx, original); err != nil || info.IsDir {
		if !IsRawFile(p) || kept.RawDevelop == nil || kept.RawDevelop.Validate() != nil || kept.RawDevelop.IsIdentity() {
			return InstructionsResult{}, nil
		}
		normalized := kept.RawDevelop.Normalized()
		kept.RawDevelop = &normalized
		original = p
	}
	return InstructionsResult{Instructions: &kept, Original: original}, nil
}

// writeInstructions keeps kept as the instructions of the photo at p, as it
// stands now. Nil drops any it had.
func writeInstructions(ctx context.Context, fsys vfs.VFS, p string, kept *EditInstructions) error {
	if kept == nil {
		if err := fsys.Delete(ctx, InstructionsPath(p), vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
			return err
		}
		return nil
	}
	photo, err := fsys.Stat(ctx, p)
	if err != nil {
		return err
	}
	kept.Photo = InstructionsPhoto{Size: photo.Size, ModTime: photo.ModTime}
	body, err := json.Marshal(kept)
	if err != nil {
		return err
	}
	return fsys.Write(ctx, InstructionsPath(p), bytes.NewReader(body), vfs.WriteOptions{})
}

// SavedAdjustments are the adjustments kept as the instructions of the photo
// at p (#4656): nil unless an adjust save kept its original and nothing has
// written the photo since. A record that is not valid adjustments, or changes
// nothing, is nil too: the photo itself is the edit, and the record only
// offers it for copying.
func SavedAdjustments(ctx context.Context, fsys vfs.VFS, p string) (*Adjustments, error) {
	p, err := cleanPath(p)
	if err != nil {
		return nil, err
	}
	kept, err := readInstructions(ctx, fsys, p)
	if err != nil || kept.Instructions == nil {
		return nil, err
	}
	adj := kept.Instructions.Adjustments
	if adj == nil || adj.validate() != nil || adj.IsIdentity() {
		return nil, nil
	}
	return adj, nil
}

// SavedRawDevelop returns the non-destructive RAW development recipe kept
// beside the camera RAW photo at p (#4208, #6028), or nil when p is not a RAW
// photo, carries no saved recipe, or changed on disk since the recipe was saved.
func SavedRawDevelop(ctx context.Context, fsys vfs.VFS, p string) (*RawDevelopRecipe, error) {
	if fsys == nil || !IsRawFile(p) {
		return nil, nil
	}
	p, err := cleanPath(p)
	if err != nil {
		return nil, err
	}
	kept, err := readInstructions(ctx, fsys, p)
	if err != nil || kept.Instructions == nil || kept.Instructions.RawDevelop == nil {
		return nil, err
	}
	recipe := kept.Instructions.RawDevelop.Normalized()
	if recipe.Validate() != nil || recipe.IsIdentity() {
		return nil, nil
	}
	return &recipe, nil
}

// OriginalParams asks whether a photo has a kept original.
type OriginalParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Path is the photo's path on FS.
	Path string
}

// OriginalResult is a photo's kept original.
type OriginalResult struct {
	// Path is the kept original's path on the same device, empty when the
	// photo has none.
	Path string
	// Size is the kept original's size in bytes.
	Size int64
}

// Original reports the kept original of a photo. A photo that was never saved
// over has none, which is an empty result and no error.
func Original(params OriginalParams) (OriginalResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return OriginalResult{}, err
	}
	info, err := params.FS.Stat(params.Ctx, OriginalPath(p))
	if errors.Is(err, vfs.ErrNotFound) || (err == nil && info.IsDir) {
		if IsRawFile(p) {
			recipe, recErr := SavedRawDevelop(params.Ctx, params.FS, p)
			if recErr != nil {
				return OriginalResult{}, recErr
			}
			if recipe != nil {
				rawInfo, statErr := params.FS.Stat(params.Ctx, p)
				if statErr != nil {
					return OriginalResult{}, notFound(statErr)
				}
				if !rawInfo.IsDir {
					return OriginalResult{Path: p, Size: rawInfo.Size}, nil
				}
			}
		}
		return OriginalResult{}, nil
	}
	if err != nil {
		return OriginalResult{}, err
	}
	return OriginalResult{Path: OriginalPath(p), Size: info.Size}, nil
}

// SaveEditParams saves an edit over a photo.
type SaveEditParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears that the photo changed. Nil publishes nothing.
	Bus *eventbus.Bus
	// Queries, when set, synchronously updates photo_hashes (preserving
	// original_content_hash) and bumps the library hash epoch (#3701).
	Queries db.Querier
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Path is the photo's path on FS.
	Path string
	// Content is the rendered edit. It is streamed and has to be an image in
	// the photo's own format.
	Content io.Reader
	// Instructions, when set, are kept as the edit's instructions beside the
	// original (#4644), so the editor can reopen it. They are kept only when
	// Content is the kept original with them applied: when this save is the
	// one that keeps the original, or when FromOriginal says Content was
	// rendered from it. Otherwise, and when nil, the photo's instructions
	// are dropped, since what it now holds is not theirs to describe.
	Instructions *EditInstructions
	// FromOriginal says Content was rendered from the photo's kept original.
	FromOriginal bool
}

// SaveEditResult reports a save.
type SaveEditResult struct {
	// KeptOriginal is true when this save put the original aside, and false
	// when an earlier save already had: the first original is the one kept.
	KeptOriginal bool
}

// Save puts the rendered edit in the photo's place, at the same path and name,
// so everything keyed on the path (albums, favorites, shares) stays with it.
// The file that was there is copied aside first, unless an original is already
// kept, and the new bytes then replace the photo in one atomic write. A crash
// between the two leaves the photo as it was with a copy of itself kept.
func (s *EditStore) Save(params SaveEditParams) (SaveEditResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return SaveEditResult{}, err
	}
	ctx, fsys := params.Ctx, params.FS
	if err := statEditPhoto(ctx, fsys, p); err != nil {
		return SaveEditResult{}, err
	}
	content := bufio.NewReaderSize(params.Content, sniffLen)
	format, err := sniff(content)
	if err != nil {
		return SaveEditResult{}, err
	}
	if !format.names(p) {
		return SaveEditResult{}, ErrFormatMismatch
	}
	unlock := s.sidecar.Lock(p)
	defer unlock()

	original := OriginalPath(p)
	if err := fsys.MkdirAll(ctx, path.Dir(original)); err != nil {
		return SaveEditResult{}, err
	}
	err = fsys.Copy(ctx, p, original, vfs.CopyOptions{IfNoneMatch: "*"})
	kept := err == nil
	if err != nil && !errors.Is(err, vfs.ErrConflict) {
		sidecarutil.RemoveIfEmpty(ctx, fsys, path.Dir(original))
		return SaveEditResult{}, notFound(err)
	}
	if err := fsys.Write(ctx, p, content, vfs.WriteOptions{}); err != nil {
		// The photo is untouched, so an original this save put aside is a
		// second copy of it and nothing else.
		if kept {
			_ = fsys.Delete(ctx, original, vfs.DeleteOptions{})
			sidecarutil.RemoveIfEmpty(ctx, fsys, path.Dir(original))
		}
		return SaveEditResult{}, err
	}
	instructions := params.Instructions
	if !kept && !params.FromOriginal {
		instructions = nil
	}
	if err := writeInstructions(ctx, fsys, p, instructions); err != nil {
		// The edit is saved; it only cannot be reopened.
		slog.Warn("photo edits: could not keep a saved edit's instructions", "path", p, "err", err)
		_ = writeInstructions(ctx, fsys, p, nil)
	}
	if err := SyncPhotoHashAfterEdit(ctx, params.Queries, fsys, params.Serial, p); err != nil {
		slog.Warn("photo edits: could not update backup status hash after edit", "path", p, "err", err)
	}
	publishChanged(params.Bus, params.Serial, p)
	return SaveEditResult{KeptOriginal: kept}, nil
}

// SaveCopyParams saves an edit as a new photo.
type SaveCopyParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears about the new file. Nil publishes nothing.
	Bus *eventbus.Bus
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Path is the path on FS of the photo that was edited.
	Path string
	// DestDir is the folder on FS the copy goes to. Empty is the photo's own.
	DestDir string
	// Content is the rendered edit, streamed.
	Content io.Reader
}

// SaveCopyResult is where the copy landed.
type SaveCopyResult struct {
	// Path is the copy's path on FS, with no leading slash.
	Path string
}

// SaveCopy writes the rendered edit as "<name> (edited).<ext>" beside the
// photo, or in DestDir, numbered " (1)", " (2)" when that name is taken. It
// never replaces a file, and the photo that was edited is not touched. The
// copy keeps the photo's extension when the content is in that format, and
// takes the content's own otherwise, so a JPEG rendered from a HEIC is named
// as a JPEG.
func (s *EditStore) SaveCopy(params SaveCopyParams) (SaveCopyResult, error) {
	p, err := cleanPath(params.Path)
	if err != nil {
		return SaveCopyResult{}, err
	}
	dir := path.Dir(p)
	if params.DestDir != "" {
		// The root cleans to "", which cleanPath refuses as a photo's path.
		if dir = sidecarutil.CleanDir(params.DestDir); dir != "" {
			if dir, err = cleanPath(dir); err != nil {
				return SaveCopyResult{}, err
			}
		}
	}
	ctx, fsys := params.Ctx, params.FS
	if err := statEditPhoto(ctx, fsys, p); err != nil {
		return SaveCopyResult{}, err
	}
	content := bufio.NewReaderSize(params.Content, sniffLen)
	format, err := sniff(content)
	if err != nil {
		return SaveCopyResult{}, err
	}
	ext := path.Ext(p)
	if !format.names(p) {
		ext = format.ext
	}
	stem := path.Base(p)
	stem = stem[:len(stem)-len(path.Ext(p))] + " (edited)"
	for i := range maxEditCopyNames {
		name := stem + ext
		if i > 0 {
			name = fmt.Sprintf("%s (%d)%s", stem, i, ext)
		}
		dest := path.Join(dir, name)
		// A taken name is refused before the content is read, so the same
		// reader goes to the next name.
		err := fsys.Write(ctx, dest, content, vfs.WriteOptions{IfNoneMatch: "*"})
		if errors.Is(err, vfs.ErrConflict) {
			continue
		}
		if err != nil {
			return SaveCopyResult{}, err
		}
		publishChanged(params.Bus, params.Serial, dest)
		return SaveCopyResult{Path: dest}, nil
	}
	return SaveCopyResult{}, ErrNoFreeName
}

// RevertParams puts a photo's original back.
type RevertParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears that the photo changed. Nil publishes nothing.
	Bus *eventbus.Bus
	// Queries, when set, synchronously restores content_hash, clears
	// original_content_hash, and bumps the library hash epoch (#3701).
	Queries db.Querier
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Path is the photo's path on FS.
	Path string
}

// RevertResult reports a revert.

// Revert replaces the photo with its kept original, byte for byte, and then
// drops the kept copy and any instructions kept beside it. The original is written over the photo rather than
// renamed onto it, so the photo's modified time moves forward: the thumbnail
// cache and the backup mirror both read an older time as "nothing changed". A
// crash between the write and the drop leaves the photo reverted with its
// original still kept, and a second revert finishes the job.
func (s *EditStore) Revert(params RevertParams) error {
	p, err := cleanPath(params.Path)
	if err != nil {
		return err
	}
	unlock := s.sidecar.Lock(p)
	defer unlock()

	ctx, fsys := params.Ctx, params.FS
	if err := statEditPhoto(ctx, fsys, p); err != nil {
		return err
	}
	original := OriginalPath(p)
	src, err := fsys.Open(ctx, original)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		if IsRawFile(p) {
			if kept, instErr := readInstructions(ctx, fsys, p); instErr == nil && kept.Instructions != nil && kept.Instructions.RawDevelop != nil {
				if err := writeInstructions(ctx, fsys, p, nil); err != nil {
					return err
				}
				sidecarutil.RemoveIfEmpty(ctx, fsys, path.Dir(original))
				publishChanged(params.Bus, params.Serial, p)
				return nil
			}
		}
		return ErrNoOriginal
	}
	if err != nil {
		return err
	}
	err = fsys.Write(ctx, p, src, vfs.WriteOptions{})
	_ = src.Close()
	if err != nil {
		return err
	}
	if err := writeInstructions(ctx, fsys, p, nil); err != nil {
		slog.Warn("photo edits: could not drop a reverted photo's instructions", "path", p, "err", err)
	}
	if err := fsys.Delete(ctx, original, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
		slog.Warn("photo edits: could not drop a reverted photo's original", "path", original, "err", err)
	}
	sidecarutil.RemoveIfEmpty(ctx, fsys, path.Dir(original))
	if err := SyncPhotoHashAfterRevert(ctx, params.Queries, fsys, params.Serial, p); err != nil {
		slog.Warn("photo edits: could not update backup status hash after revert", "path", p, "err", err)
	}
	publishChanged(params.Bus, params.Serial, p)
	return nil
}

// FollowParams carries a kept original along with a photo that moved.
type FollowParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	OldPath string
	NewPath string
}

// FollowResult reports whether an original moved.
type FollowResult struct {
	Moved bool
}

// Follow moves the kept original of the photo that was at OldPath to sit
// beside it at NewPath. It moves nothing unless the photo really left OldPath
// for NewPath: an original at OldPath whose photo is still there belongs to
// that photo. An original already at NewPath belonged to the file the move
// replaced, and gives way. A folder needs nothing: its originals travel
// inside it.
func (s *EditStore) Follow(params FollowParams) (FollowResult, error) {
	moved, err := s.sidecar.Follow(sidecarutil.FollowParams{
		Ctx:        params.Ctx,
		FS:         params.FS,
		OldPath:    params.OldPath,
		NewPath:    params.NewPath,
		ErrInvalid: ErrInvalidPath,
	})
	return FollowResult{Moved: moved}, err
}

// SweepParams removes the originals in one folder whose photo is gone for
// good.
type SweepParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Dir is the folder, namespace-relative; "" is the root.
	Dir string
	// Restorable reports whether the trash holds an item that would restore
	// to a path. An original whose photo is in the trash is kept for its
	// return.
	Restorable func(p string) bool
}

// SweepResult lists the photos whose originals were removed.
type SweepResult struct {
	Removed []string
}

// Sweep removes every kept original in Dir whose photo neither exists nor
// waits in the trash.
func (s *EditStore) Sweep(params SweepParams) (SweepResult, error) {
	removed, err := s.sidecar.Sweep(sidecarutil.SweepParams{
		Ctx:        params.Ctx,
		FS:         params.FS,
		Dir:        params.Dir,
		Restorable: params.Restorable,
	})
	return SweepResult{Removed: removed}, err
}

// WatchParams keeps originals beside their photos.
type WatchParams struct {
	// Ctx stops the watcher when canceled; nil watches until the bus closes.
	Ctx context.Context
	Bus *eventbus.Bus
	// Registry holds one files namespace per device.
	Registry vfs.Registry
}

// Watch subscribes to the bus and follows every device's files: a moved
// photo's original moves with it, and once something leaves the trash for
// good, the folders a file was trashed from are swept. The subscription is
// made before Watch returns, so no event published afterwards is missed.
func (s *EditStore) Watch(params WatchParams) {
	if s == nil {
		return
	}
	s.sidecar.Watch(sidecarutil.WatchParams{Ctx: params.Ctx, Bus: params.Bus, Registry: params.Registry})
}

// sniffLen is how much of the edited content is read to tell its format:
// what http.DetectContentType looks at.
const sniffLen = 512

// maxEditCopyNames bounds how many "(edited) (n)" names SaveCopy tries before it
// gives up on finding a free one.
const maxEditCopyNames = 100

// format is an image format an edit can be saved in.
type format struct {
	// mime is what http.DetectContentType reports for it.
	mime string
	// ext is the extension a new file in this format gets.
	ext string
	// exts are the lowercase extensions a file in this format may carry.
	exts []string
}

// formats are the image formats the first bytes identify. HEIC, AVIF and TIFF
// are not among them: nothing renders an edit into those.
var formats = []format{
	{mime: "image/jpeg", ext: ".jpg", exts: []string{".jpg", ".jpeg", ".jpe", ".jfif"}},
	{mime: "image/png", ext: ".png", exts: []string{".png"}},
	{mime: "image/webp", ext: ".webp", exts: []string{".webp"}},
	{mime: "image/gif", ext: ".gif", exts: []string{".gif"}},
	{mime: "image/bmp", ext: ".bmp", exts: []string{".bmp"}},
}

// storedSize is the output's size as stored: turned back to the source's
// frame when a JPEG keeps its EXIF orientation.
func storedSize(p *LoadedPhoto, out Output) (int, int) {
	if p.keepStored && renderSwapsAxes(p.orientation) {
		return out.Height, out.Width
	}
	return out.Width, out.Height
}

// encode writes the output to w, a band of rows at a time.
func encode(ctx context.Context, w io.Writer, p *LoadedPhoto, out Output) error {
	if ctx != nil {
		w = ctxWriter{ctx: ctx, w: w}
	}
	sw, sh := storedSize(p, out)
	rows := out.BandRows
	if rows < 1 {
		rows = DefaultBandRows
	}
	if p.outFormat != "png" {
		// The JPEG encoder reads blocks of 16 rows; a band edge inside one
		// would render the bands either side of it again for every block
		// across.
		rows = (rows + jpegBlockRows - 1) / jpegBlockRows * jpegBlockRows
	}
	rows = min(rows, sh)
	img := &bandImage{
		ctx:     ctx,
		p:       p,
		out:     out,
		rows:    rows,
		bounds:  image.Rect(0, 0, sw, sh),
		band:    image.NewRGBA(image.Rect(0, 0, sw, rows)),
		upright: image.NewRGBA(image.Rect(0, 0, sw, rows)),
	}
	img.band.Rect = image.Rectangle{}
	var err error
	if p.outFormat == "png" {
		err = png.Encode(w, img)
	} else {
		bw := bufio.NewWriter(w)
		if err = jpeg.Encode(spliceAfterSOI(bw, stampSize(p.metadata, sw, sh)), img, &jpeg.Options{Quality: jpegQuality}); err == nil {
			err = bw.Flush()
		}
	}
	if err != nil {
		return err
	}
	if ctx != nil {
		return ctx.Err()
	}
	return nil
}

// renderBand renders the stored rows y0 to y1. Upright, the renderer draws
// straight into the band; otherwise it draws the rectangle of the upright
// output the band covers, which is turned into the stored frame.
func (b *bandImage) renderBand(y0, y1 int) {
	sw, sh := b.bounds.Dx(), b.bounds.Dy()
	b.band.Rect = image.Rect(0, y0, sw, y1)
	if b.ctx != nil && b.ctx.Err() != nil {
		return
	}
	orientation := 1
	if b.p.keepStored {
		orientation = b.p.orientation
	}
	if orientation == 1 {
		b.out.Renderer.Render(b.band)
		return
	}
	ax, ay := toUpright(orientation, sw, sh, 0, y0)
	bx, by := toUpright(orientation, sw, sh, sw-1, y1-1)
	r := image.Rect(min(ax, bx), min(ay, by), max(ax, bx)+1, max(ay, by)+1)
	b.upright.Rect = r
	b.upright.Stride = 4 * r.Dx()
	b.upright.Pix = b.upright.Pix[:cap(b.upright.Pix)][:4*r.Dx()*r.Dy()]
	b.out.Renderer.Render(b.upright)
	for y := y0; y < y1; y++ {
		for x := range sw {
			ux, uy := toUpright(orientation, sw, sh, x, y)
			b.band.SetRGBA(x, y, b.upright.RGBAAt(ux, uy))
		}
	}
}

// fetcher reads pixels straight from the decoded types that are common, and
// through At from the rest. Coordinates count from the image's origin.
func fetcher(img image.Image) fetchFunc {
	origin := img.Bounds().Min
	switch src := img.(type) {
	case *image.YCbCr:
		return func(x, y int) color.RGBA {
			c := src.YCbCrAt(origin.X+x, origin.Y+y)
			r, g, b := color.YCbCrToRGB(c.Y, c.Cb, c.Cr)
			return color.RGBA{R: r, G: g, B: b, A: 255}
		}
	case *image.RGBA:
		return func(x, y int) color.RGBA {
			return src.RGBAAt(origin.X+x, origin.Y+y)
		}
	case *image.Gray:
		return func(x, y int) color.RGBA {
			v := src.GrayAt(origin.X+x, origin.Y+y).Y
			return color.RGBA{R: v, G: v, B: v, A: 255}
		}
	}
	return func(x, y int) color.RGBA {
		return color.RGBAModel.Convert(img.At(origin.X+x, origin.Y+y)).(color.RGBA)
	}
}

// renderSwapsAxes reports whether an EXIF orientation turns the photo a quarter.
func renderSwapsAxes(orientation int) bool {
	return orientation >= 5 && orientation <= 8
}

// toUpright maps pixel (x, y) of a w × h image as stored to the pixel its
// EXIF orientation shows it at. http://sylvana.net/jpegcrop/exif_orientation.html
func toUpright(orientation, w, h, x, y int) (int, int) {
	switch orientation {
	case 2:
		return w - 1 - x, y
	case 3:
		return w - 1 - x, h - 1 - y
	case 4:
		return x, h - 1 - y
	case 5:
		return y, x
	case 6:
		return h - 1 - y, x
	case 7:
		return h - 1 - y, w - 1 - x
	case 8:
		return y, w - 1 - x
	}
	return x, y
}

// fromUpright is toUpright's inverse, for a w × h image as stored.
func fromUpright(orientation, w, h, ux, uy int) (int, int) {
	switch orientation {
	case 2:
		return w - 1 - ux, uy
	case 3:
		return w - 1 - ux, h - 1 - uy
	case 4:
		return ux, h - 1 - uy
	case 5:
		return uy, ux
	case 6:
		return uy, h - 1 - ux
	case 7:
		return w - 1 - uy, h - 1 - ux
	case 8:
		return w - 1 - uy, ux
	}
	return ux, uy
}

// cspell:ignore photorenderutil photoretouchutil

// jpegMetadata reads the segments of a JPEG worth keeping on its edited
// version: JFIF, EXIF, the ICC color profile, and comments. XMP is left out,
// because a motion photo's XMP points at a video the new file does not
// carry, and so are the multi-picture index (whose extra images follow the
// old encoding) and Adobe's color transform, which describe the old
// encoding. The EXIF is scrubbed of the pictures it carries of the photo as
// it was. It reads up to the first scan, and keeps at most maxMetadataBytes.
func jpegMetadata(r io.Reader) ([]byte, error) {
	br := bufio.NewReader(r)
	var soi [2]byte
	if _, err := io.ReadFull(br, soi[:]); err != nil || soi != [2]byte{0xff, 0xd8} {
		return nil, nil
	}
	var out bytes.Buffer
	for {
		b, err := br.ReadByte()
		if err != nil {
			return out.Bytes(), nil
		}
		if b != 0xff {
			continue
		}
		marker, err := br.ReadByte()
		for err == nil && marker == 0xff {
			marker, err = br.ReadByte()
		}
		if err != nil || marker == 0xda || marker == 0xd9 {
			return out.Bytes(), nil
		}
		if marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8) {
			continue
		}
		var lenBuf [2]byte
		if _, err := io.ReadFull(br, lenBuf[:]); err != nil {
			return out.Bytes(), nil
		}
		n := int(binary.BigEndian.Uint16(lenBuf[:])) - 2
		if n < 0 {
			return out.Bytes(), nil
		}
		payload := make([]byte, n)
		if _, err := io.ReadFull(br, payload); err != nil {
			return out.Bytes(), nil
		}
		if !keepSegment(marker, payload) || out.Len()+n+4 > maxMetadataBytes {
			continue
		}
		if marker == 0xe1 {
			scrubExif(payload[len(renderExifHeader):])
		}
		out.Write([]byte{0xff, marker})
		out.Write(lenBuf[:])
		out.Write(payload)
	}
}

// renderExifHeader opens an APP1 segment that holds EXIF.
const renderExifHeader = "Exif\x00\x00"

// keepSegment reports whether a JPEG segment is metadata the edited photo
// keeps.
func keepSegment(marker byte, payload []byte) bool {
	switch marker {
	case 0xe0:
		return bytes.HasPrefix(payload, []byte("JFIF\x00"))
	case 0xe1:
		return bytes.HasPrefix(payload, []byte(renderExifHeader))
	case 0xe2:
		return bytes.HasPrefix(payload, []byte("ICC_PROFILE\x00"))
	case 0xfe:
		return true
	}
	return false
}

// EXIF tags scrubExif reads.
const (
	tagExifIFD         = 0x8769
	tagMakerNote       = 0x927c
	tagThumbnailOffset = 0x0201
	tagThumbnailLength = 0x0202
	tagStripOffsets    = 0x0111
	tagStripByteCounts = 0x0117
)

// EXIF tags stampSize writes in IFD0, beside the Exif IFD's
// tagPixelXDimension and tagPixelYDimension.
const (
	tagImageWidth  = 0x0100
	tagImageLength = 0x0101
)

// scrubExif blanks, in place, the pictures an EXIF block (a TIFF structure)
// carries of the photo as it was: the thumbnail in IFD1, which is unlinked,
// and the maker note, where cameras keep a preview of their own. Left in,
// they would show what an edit removed, such as a blurred face. Everything
// else, the date taken and the orientation among it, is kept. A block it
// cannot follow is left as it is past the point it stopped.
func scrubExif(tiff []byte) {
	order, ok := tiffOrder(tiff)
	if !ok {
		return
	}
	ifd0 := int(order.Uint32(tiff[4:8]))
	entries, next, ok := readIFD(tiff, order, ifd0)
	if !ok {
		return
	}
	for _, e := range entries {
		if e.tag != tagExifIFD {
			continue
		}
		exif, _, ok := readIFD(tiff, order, int(e.value))
		if !ok {
			continue
		}
		for _, x := range exif {
			if x.tag == tagMakerNote && x.count > 4 {
				blank(tiff, int(x.value), int(x.count))
			}
		}
	}
	ifd1 := int(order.Uint32(tiff[next : next+4]))
	if ifd1 == 0 {
		return
	}
	thumb, _, ok := readIFD(tiff, order, ifd1)
	if ok {
		values := map[uint16]uint32{}
		for _, e := range thumb {
			if e.count == 1 {
				values[e.tag] = e.value
			}
		}
		blank(tiff, int(values[tagThumbnailOffset]), int(values[tagThumbnailLength]))
		blank(tiff, int(values[tagStripOffsets]), int(values[tagStripByteCounts]))
	}
	order.PutUint32(tiff[next:next+4], 0)
}

// stampSize returns a copy of the segments jpegMetadata kept, with the size
// their EXIF gives set to width × height, the edited photo's size as stored.
// A size the EXIF does not carry is not added. The segments passed in are
// left alone, because every output of one photo shares them.
func stampSize(metadata []byte, width, height int) []byte {
	stamped := bytes.Clone(metadata)
	for rest := stamped; len(rest) >= 4; {
		end := 2 + int(binary.BigEndian.Uint16(rest[2:4]))
		if end < 4 || end > len(rest) {
			break
		}
		if payload := rest[4:end]; rest[1] == 0xe1 && bytes.HasPrefix(payload, []byte(renderExifHeader)) {
			stampExifSize(payload[len(renderExifHeader):], uint32(width), uint32(height))
		}
		rest = rest[end:]
	}
	return stamped
}

// stampExifSize sets, in place, the size an EXIF block (a TIFF structure)
// gives the photo, in the Exif IFD and in IFD0.
func stampExifSize(tiff []byte, width, height uint32) {
	order, ok := tiffOrder(tiff)
	if !ok {
		return
	}
	ifd0 := int(order.Uint32(tiff[4:8]))
	entries, _, ok := readIFD(tiff, order, ifd0)
	if !ok {
		return
	}
	setIFDValues(tiff, order, ifd0, map[uint16]uint32{tagImageWidth: width, tagImageLength: height})
	for _, e := range entries {
		if e.tag == tagExifIFD {
			setIFDValues(tiff, order, int(e.value),
				map[uint16]uint32{tagPixelXDimension: width, tagPixelYDimension: height})
		}
	}
}

// setIFDValues overwrites, in place, the single SHORT or LONG values that the
// directory at off holds for the tags in values.
func setIFDValues(tiff []byte, order binary.ByteOrder, off int, values map[uint16]uint32) {
	entries, _, ok := readIFD(tiff, order, off)
	if !ok {
		return
	}
	for i, e := range entries {
		value, ok := values[e.tag]
		if !ok || e.count != 1 {
			continue
		}
		field := tiff[off+2+12*i:][:12]
		switch order.Uint16(field[2:4]) {
		case 3:
			order.PutUint16(field[8:10], uint16(value))
		case 4:
			order.PutUint32(field[8:12], value)
		}
	}
}

// tiffOrder reads the byte order a TIFF structure declares.
func tiffOrder(tiff []byte) (binary.ByteOrder, bool) {
	if len(tiff) < 8 {
		return nil, false
	}
	switch string(tiff[:2]) {
	case "II":
		return binary.LittleEndian, true
	case "MM":
		return binary.BigEndian, true
	}
	return nil, false
}

// renderIFDEntry is one entry of a TIFF directory. value is the entry's value when
// it fits in four bytes, and the offset of its data otherwise.
type renderIFDEntry struct {
	tag   uint16
	count uint32
	value uint32
}

// readIFD reads the directory at off, and where the offset of the next one
// is stored.
func readIFD(tiff []byte, order binary.ByteOrder, off int) (entries []renderIFDEntry, next int, ok bool) {
	if off < 8 || off+2 > len(tiff) {
		return nil, 0, false
	}
	n := int(order.Uint16(tiff[off : off+2]))
	next = off + 2 + 12*n
	if next+4 > len(tiff) {
		return nil, 0, false
	}
	for i := range n {
		e := tiff[off+2+12*i:]
		typ := order.Uint16(e[2:4])
		count := order.Uint32(e[4:8])
		value := order.Uint32(e[8:12])
		if typ == 3 && count == 1 {
			// A SHORT is stored in the first two bytes of the value field.
			value = uint32(order.Uint16(e[8:10]))
		}
		entries = append(entries, renderIFDEntry{tag: order.Uint16(e[0:2]), count: count, value: value})
	}
	return entries, next, true
}

// blank zeroes n bytes of tiff from off, when they lie inside it.
func blank(tiff []byte, off, n int) {
	if off < 8 || n <= 0 || off > len(tiff) || n > len(tiff)-off {
		return
	}
	clear(tiff[off : off+n])
}

// spliceAfterSOI passes the first two bytes written, a JPEG's SOI marker,
// through to w, then writes insert, then everything else.
func spliceAfterSOI(w io.Writer, insert []byte) io.Writer {
	seen := 0
	return writerFunc(func(p []byte) (int, error) {
		if seen >= 2 || len(insert) == 0 {
			seen += len(p)
			return w.Write(p)
		}
		head := min(2-seen, len(p))
		if _, err := w.Write(p[:head]); err != nil {
			return 0, err
		}
		seen += head
		if seen == 2 {
			if _, err := w.Write(insert); err != nil {
				return head, err
			}
		}
		n, err := w.Write(p[head:])
		seen += n
		return head + n, err
	})
}

// cspell:ignore photorenderutil photoretouchutil

// ErrUnsupportedImage is a photo the Quark cannot decode, such as a
// camera RAW file or a damaged one.
var ErrUnsupportedImage error = serverutil.NewHttpError(http.StatusUnsupportedMediaType, "the Quark cannot edit photos in this format")

// LoadedPhoto is a decoded photo, seen upright. Coordinates count from its top-left
// corner as a person sees it, whatever EXIF orientation the file carries.
type LoadedPhoto struct {
	fetch       fetchFunc
	orientation int
	srcW, srcH  int
	// outFormat is "jpeg" or "png".
	outFormat string
	// keepStored writes the output in the source's stored frame, with its
	// EXIF orientation carried over: a JPEG.
	keepStored bool
	metadata   []byte
}

// Size is the photo's upright width and height in pixels.
func (p *LoadedPhoto) Size() (int, int) {
	if renderSwapsAxes(p.orientation) {
		return p.srcH, p.srcW
	}
	return p.srcW, p.srcH
}

// At is the upright pixel at (x, y), premultiplied. A point outside the
// photo is the nearest pixel on its edge.
func (p *LoadedPhoto) At(x, y int) color.RGBA {
	w, h := p.Size()
	x, y = min(max(x, 0), w-1), min(max(y, 0), h-1)
	sx, sy := fromUpright(p.orientation, p.srcW, p.srcH, x, y)
	return p.fetch(sx, sy)
}

// Sample reads the upright photo at a continuous point, bilinearly between
// the four pixels whose centers surround it, premultiplied, as R, G, B and A
// from 0 to 255. Pixel (x, y) covers [x, x+1) × [y, y+1), so a point at its
// center reads it alone. A point past the outermost centers reads the
// nearest pixels on the edge; a NaN point reads transparent.
func (p *LoadedPhoto) Sample(x, y float64) [4]float64 {
	if math.IsNaN(x) || math.IsNaN(y) {
		return [4]float64{}
	}
	w, h := p.Size()
	px := min(max(x-0.5, 0), float64(w-1))
	py := min(max(y-0.5, 0), float64(h-1))
	x0, y0 := int(px), int(py)
	x1, y1 := min(x0+1, w-1), min(y0+1, h-1)
	tx, ty := px-float64(x0), py-float64(y0)
	var c [4]float64
	for _, q := range [4]struct {
		x, y int
		w    float64
	}{
		{x0, y0, (1 - tx) * (1 - ty)}, {x1, y0, tx * (1 - ty)},
		{x0, y1, (1 - tx) * ty}, {x1, y1, tx * ty},
	} {
		if q.w == 0 {
			continue
		}
		v := p.At(q.x, q.y)
		c[0] += float64(v.R) * q.w
		c[1] += float64(v.G) * q.w
		c[2] += float64(v.B) * q.w
		c[3] += float64(v.A) * q.w
	}
	return c
}

// Renderer draws an edited photo a rectangle at a time.
type Renderer interface {
	// Render fills dst.Rect, in the output's upright coordinates, with the
	// edited photo. The pipeline calls it once per band, in order, and a
	// rectangle never reaches outside the output.
	Render(dst *image.RGBA)
}

// Output is what an edit renders to.
type Output struct {
	// Width and Height are the output's upright size.
	Width, Height int
	// BandRows is how many rows, as stored, Render is asked for at once,
	// rounded up to a multiple of 16 for a JPEG. Zero is DefaultBandRows. A renderer that reads around each pixel asks
	// for more, so the margin it reads is shared by more rows.
	BandRows int
	Renderer Renderer
}

// DefaultBandRows is the band a renderer is asked for when its Output does
// not say.
const DefaultBandRows = 16

// jpegBlockRows is how many rows each block image/jpeg encodes spans, with
// its chroma halved each way; a JPEG's band is a multiple of it.
const jpegBlockRows = 16

// PrepareFunc turns a decoded photo into the edit's output. An error stops
// the render before anything is written.
type PrepareFunc func(p *LoadedPhoto) (Output, error)

// Decode reads the photo's orientation and metadata and decodes it once. The
// source is read from the start, more than once. name is the photo's file
// name, which names its metadata format. An image over photoutil's decode
// budget is photoutil.ErrImageTooLarge; one that does not decode is
// ErrUnsupportedImage.
func Decode(src io.ReadSeeker, name string) (*LoadedPhoto, error) {
	orientation := sourceOrientation(src, ImageFormatFromPath(name))
	if orientation < 1 || orientation > 8 {
		orientation = 1
	}
	if _, err := src.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}
	img, decoded, err := DecodeImage(src)
	if errors.Is(err, ErrImageTooLarge) {
		return nil, err
	}
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrUnsupportedImage, err)
	}
	b := img.Bounds()
	p := &LoadedPhoto{
		fetch:       fetcher(img),
		orientation: orientation,
		srcW:        b.Dx(),
		srcH:        b.Dy(),
		outFormat:   "jpeg",
	}
	switch decoded {
	case "png":
		p.outFormat = "png"
	case "jpeg":
		p.keepStored = true
		if _, err := src.Seek(0, io.SeekStart); err != nil {
			return nil, err
		}
		if p.metadata, err = jpegMetadata(src); err != nil {
			return nil, err
		}
	}
	return p, nil
}

// EncodeParams encodes an edit's output.
type EncodeParams struct {
	// Ctx stops encoding when canceled. Nil never cancels.
	Ctx         context.Context
	LoadedPhoto *LoadedPhoto
	Output      Output
	// Dest receives the encoded photo.
	Dest io.Writer
}

// EncodeResult describes an encoded photo.
type EncodeResult struct {
	// Format is "jpeg" or "png".
	Format string
	// Width and Height are the encoded photo's size as stored, before any
	// EXIF orientation a JPEG carries over.
	Width, Height int
}

// Encode writes the output, a band of rows at a time: a PNG for a PNG, and a
// JPEG, in the source's stored frame with its metadata, for anything else.
func Encode(params EncodeParams) (EncodeResult, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return EncodeResult{}, err
		}
	}
	p, out := params.LoadedPhoto, params.Output
	if out.Width < 1 || out.Height < 1 || out.Renderer == nil {
		return EncodeResult{}, errors.New("photorenderutil: empty output")
	}
	if err := encode(params.Ctx, params.Dest, p, out); err != nil {
		return EncodeResult{}, err
	}
	w, h := storedSize(p, out)
	return EncodeResult{Format: p.outFormat, Width: w, Height: h}, nil
}

// SaveRenderedParams renders an edit from a photo and finishes it.
type SaveRenderedParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears about the file written. Nil publishes nothing.
	Bus *eventbus.Bus
	// Queries, when set, synchronously updates photo_hashes on replace edits (#3701).
	Queries db.Querier
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Store finishes the edit and keeps the original.
	Store *EditStore
	// Path is the photo's path on FS.
	Path string
	// Source is the file on FS the edit is rendered from. Empty is Path; the
	// photo's kept original is the other choice (#4644).
	Source string
	// AsCopy writes the result as a new photo instead of over this one.
	AsCopy bool
	// DestDir is, with AsCopy, the folder the copy goes to. Empty is the
	// photo's own.
	DestDir string
	// Prepare turns the decoded photo into the edit's output.
	Prepare PrepareFunc
	// Instructions are kept beside the original on a save over the photo,
	// as SaveEditParams.Instructions says.
	Instructions *EditInstructions
}

// SaveRenderedResult is where the edit landed.
type SaveRenderedResult struct {
	// Path is the photo itself after a save over it, or the new copy.
	Path string
}

// Save decodes the photo at Path, renders the edit Prepare makes of it, and
// streams it into photoeditutil's Save or SaveCopy. Saving over a photo the
// Quark can only write as a JPEG (a WebP, say) is
// photoeditutil.ErrFormatMismatch, and the copy is the way to keep that edit.
func SaveRendered(params SaveRenderedParams) (SaveRenderedResult, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return SaveRenderedResult{}, err
		}
	}
	source := params.Source
	if source == "" {
		source = params.Path
	}
	f, err := params.FS.Open(params.Ctx, source)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return SaveRenderedResult{}, ErrNotFound
	}
	if err != nil {
		return SaveRenderedResult{}, err
	}
	defer func() { _ = f.Close() }()
	photo, err := Decode(f, source)
	if err != nil {
		return SaveRenderedResult{}, err
	}
	out, err := params.Prepare(photo)
	if err != nil {
		return SaveRenderedResult{}, err
	}

	pr, pw := io.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		_, err := Encode(EncodeParams{Ctx: params.Ctx, LoadedPhoto: photo, Output: out, Dest: pw})
		pw.CloseWithError(err)
	}()
	result := SaveRenderedResult{Path: params.Path}
	if params.AsCopy {
		var copied SaveCopyResult
		copied, err = params.Store.SaveCopy(SaveCopyParams{
			Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Serial: params.Serial,
			Path: params.Path, DestDir: params.DestDir, Content: pr,
		})
		result.Path = copied.Path
	} else {
		_, err = params.Store.Save(SaveEditParams{
			Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Queries: params.Queries, Serial: params.Serial,
			Path: params.Path, Content: pr,
			Instructions: params.Instructions, FromOriginal: source != params.Path,
		})
	}
	// A save that stopped reading early leaves the encoder blocked on the
	// pipe; this unblocks it.
	_ = pr.CloseWithError(errSaveFinished)
	<-done
	if err != nil {
		return SaveRenderedResult{}, err
	}
	return result, nil
}

// cspell:ignore photorenderutil photoretouchutil

// jpegQuality is the quality an edited JPEG is written at: high enough that
// one round of editing does not show.
const jpegQuality = 92

// maxMetadataBytes bounds the metadata carried over from a JPEG. EXIF and an
// ICC profile are a few hundred kilobytes at most; this only stops a file
// made of nothing but segments from being buffered whole.
const maxMetadataBytes = 4 << 20

// errSaveFinished closes the pipe from the encoder once the save stopped
// reading.
var errSaveFinished = errors.New("photorenderutil: save finished")

// fetchFunc reads the stored source's pixel at (x, y), premultiplied.
type fetchFunc func(x, y int) color.RGBA

// bandImage is the output as an image.Image whose pixels are rendered a band
// of rows at a time, as an encoder reads them, in the frame it is stored in.
type bandImage struct {
	ctx    context.Context
	p      *LoadedPhoto
	out    Output
	rows   int
	bounds image.Rectangle
	// band holds the stored rows rendered last.
	band *image.RGBA
	// upright is the rectangle of the upright output a band covers, which
	// the renderer fills.
	upright *image.RGBA
}

// ColorModel is RGBA.
func (b *bandImage) ColorModel() color.Model { return color.RGBAModel }

// Bounds is the output's size as stored, from the origin.
func (b *bandImage) Bounds() image.Rectangle { return b.bounds }

// At renders the band holding row y, unless it is the one rendered last.
func (b *bandImage) At(x, y int) color.Color {
	if !(image.Point{X: x, Y: y}).In(b.bounds) {
		return color.RGBA{}
	}
	if y < b.band.Rect.Min.Y || y >= b.band.Rect.Max.Y {
		y0 := y - y%b.rows
		b.renderBand(y0, min(y0+b.rows, b.bounds.Dy()))
	}
	return b.band.RGBAAt(x, y)
}

// writerFunc adapts a function to io.Writer.
type writerFunc func(p []byte) (int, error)

func (f writerFunc) Write(p []byte) (int, error) { return f(p) }

// ctxWriter fails every Write once ctx is canceled, so an encoder stops
// writing promptly instead of finishing a canceled photo.
type ctxWriter struct {
	ctx context.Context
	w   io.Writer
}

func (cw ctxWriter) Write(p []byte) (int, error) {
	if err := cw.ctx.Err(); err != nil {
		return 0, err
	}
	return cw.w.Write(p)
}

// cspell:ignore photorenderutil photoretouchutil
