package photopresetutil

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"path"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// presetsPath is the account's presets file: users/<username>/.quark-photo-presets.json.
func presetsPath(username string) string {
	return path.Join(authutil.HomeRelPath(username), storageutil.PhotoPresetsFileName)
}

// readPresets reads an account's presets. No file is no presets.
func readPresets(ctx context.Context, files vfs.VFS, username string) ([]Preset, error) {
	f, err := files.Open(ctx, presetsPath(username))
	if errors.Is(err, vfs.ErrNotFound) {
		return []Preset{}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("open presets: %w", err)
	}
	defer func() { _ = f.Close() }()
	// The file is ours and small, but it sits in a folder its account can
	// write to, so it is read through a limit all the same.
	limited := io.LimitReader(f, maxFileBytes+1)
	var file presetsFile
	dec := json.NewDecoder(limited)
	if err := dec.Decode(&file); err != nil {
		return nil, fmt.Errorf("read presets: %w", err)
	}
	if file.Presets == nil {
		file.Presets = []Preset{}
	}
	return file.Presets, nil
}

// update reads an account's presets, lets change rewrite them, and writes
// them back, all under the store's lock. An error from change writes
// nothing.
func (s *Store) update(ctx context.Context, files vfs.VFS, username string, change func([]Preset) ([]Preset, error)) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	home, err := files.Stat(ctx, authutil.HomeRelPath(username))
	if errors.Is(err, vfs.ErrNotFound) || (err == nil && !home.IsDir) {
		return ErrNoHome
	}
	if err != nil {
		return fmt.Errorf("stat home: %w", err)
	}
	presets, err := readPresets(ctx, files, username)
	if err != nil {
		return err
	}
	presets, err = change(presets)
	if err != nil {
		return err
	}
	body, err := json.Marshal(presetsFile{Version: fileVersion, Presets: presets})
	if err != nil {
		return err
	}
	if err := files.Write(ctx, presetsPath(username), bytes.NewReader(body), vfs.WriteOptions{
		ContentType: "application/json", ExpectedSize: int64(len(body)),
	}); err != nil {
		return fmt.Errorf("write presets: %w", err)
	}
	return nil
}

// cleanName trims a preset name and checks its length.
func cleanName(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" || utf8.RuneCountInString(name) > MaxNameRunes {
		return "", ErrInvalidName
	}
	return name, nil
}

// nameTaken reports whether a preset other than the one with id except is
// called name, without regard to case.
func nameTaken(presets []Preset, name, except string) bool {
	for _, p := range presets {
		if p.ID != except && strings.EqualFold(p.Name, name) {
			return true
		}
	}
	return false
}

// indexOf is the index of the preset with id, or -1.
func indexOf(presets []Preset, id string) int {
	for i, p := range presets {
		if p.ID == id {
			return i
		}
	}
	return -1
}

// newID is a random preset id.
func newID() (string, error) {
	b := make([]byte, 8)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

// jobName is how an apply job reads in the jobs list.
func jobName(job ApplyJobParams) string {
	photos := fmt.Sprintf("%d photos", len(job.Photos))
	if len(job.Photos) == 1 {
		photos = "1 photo"
	}
	if job.PresetName == "" {
		return "Edit " + photos
	}
	return fmt.Sprintf("Apply %q to %s", job.PresetName, photos)
}

// decodeJob reads an apply job's params.
func decodeJob(raw json.RawMessage) (ApplyJobParams, error) {
	var job ApplyJobParams
	if err := json.Unmarshal(raw, &job); err != nil {
		return job, fmt.Errorf("decode apply params: %w", err)
	}
	return job, nil
}

// publicApplyJobParams is the client-facing view of ApplyJobParams. It omits
// photo paths so private or later-revoked paths never appear on GET /jobs or
// job_* events.
type publicApplyJobParams struct {
	PresetName  string                      `json:"presetName"`
	PhotoCount  int                         `json:"photoCount"`
	Adjustments photoadjustutil.Adjustments `json:"adjustments"`
	AsCopies    bool                        `json:"asCopies"`
}

// redactJobParams strips photo paths from stored ApplyJobParams before a job
// is returned by the queue or published as an event.
func redactJobParams(raw json.RawMessage) json.RawMessage {
	job, err := decodeJob(raw)
	if err != nil {
		return json.RawMessage("{}")
	}
	redacted, err := json.Marshal(publicApplyJobParams{
		PresetName:  job.PresetName,
		PhotoCount:  len(job.Photos),
		Adjustments: job.Adjustments,
		AsCopies:    job.AsCopies,
	})
	if err != nil {
		return json.RawMessage("{}")
	}
	return redacted
}

// loadView reads the account's marks, with the private collection open: the
// job only reads them to carry them to copies.
func loadView(ctx context.Context, database *db.DatabaseSqlc, userID int64) (visibilityutil.View, error) {
	if database == nil {
		return visibilityutil.View{}, nil
	}
	loaded, err := visibilityutil.Load(visibilityutil.LoadParams{
		Ctx: ctx, Queries: database.Queries, UserID: userID, Unlocked: true,
	})
	return loaded.View, err
}

// applyOne edits one photo and reports whether the edit went to a copy. A
// save over a photo in a format the Quark cannot write falls back to a copy,
// which is the only way the editor offers to keep an edit of one.
func applyOne(params ApplyParams, photo ApplyPhoto) (asCopy bool, err error) {
	ctx := params.Ctx
	relPath := accessutil.Canonical(photo.RelPath)
	check := params.Access.Check(photo.Serial, relPath, accessutil.Read)
	if !check.Readable {
		return false, photoeditutil.ErrNotFound
	}
	canWrite := func(p string) bool { return params.Access.Check(photo.Serial, p, accessutil.Write).Allowed }
	asCopy = params.Job.AsCopies
	if !asCopy && !canWrite(relPath) {
		return false, ErrReadOnly
	}
	if asCopy && !canWrite(path.Dir(relPath)) {
		return true, ErrReadOnly
	}
	fsys, err := photoutil.DeviceFS(params.Registry, photo.Serial)
	if err != nil {
		return asCopy, err
	}
	if sem := params.IOSemaphore; sem != nil {
		if !sem.AcquireDefault(ctx) {
			return asCopy, fmt.Errorf("no decode slot for %s", relPath)
		}
		defer sem.Release()
	}
	save := func(toCopy bool) (photoadjustutil.SaveResult, error) {
		return photoadjustutil.Save(photoadjustutil.SaveParams{
			Ctx: ctx, FS: fsys, Bus: params.EventBus, Serial: photo.Serial, Store: params.Edits,
			Path: relPath, AsCopy: toCopy, Adjustments: params.Job.Adjustments,
		})
	}
	saved, err := save(asCopy)
	if !asCopy && errors.Is(err, photoeditutil.ErrFormatMismatch) && canWrite(path.Dir(relPath)) {
		asCopy = true
		saved, err = save(true)
	}
	if err != nil || !asCopy {
		return asCopy, err
	}
	recordCopy(params, photo.Serial, relPath, accessutil.Canonical(saved.Path))
	return true, nil
}

// recordCopy makes the account the owner of a copy and gives it the
// account's marks on the photo it came from. A failure is logged: the copy
// is made, and the account can still mark it.
func recordCopy(params ApplyParams, serial, from, to string) {
	if params.Database == nil {
		return
	}
	accessutil.RecordOwner(params.Ctx, params.Database, params.Access, serial, to)
	if _, err := visibilityutil.CarryMarks(visibilityutil.CarryMarksParams{
		Ctx: params.Ctx, Queries: params.Database.Queries, UserID: params.UserID,
		View: params.View, Serial: serial, From: from, To: to,
	}); err != nil {
		slog.Error("photo presets: could not carry a mark to a copy", "path", to, "err", err)
	}
}
