package music

import (
	"context"
	"errors"
	"net/http"
	"path"
	"strings"
	"unicode/utf8"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

var (
	// ErrLyricsTooLong is returned by SaveLyrics for text above
	// MaxLyricsBytes or with more lines than one track's lyrics answer with.
	ErrLyricsTooLong = errors.New("music: the lyrics are too long")
	// ErrLyricsInvalid is returned by SaveLyrics for text that is not UTF-8
	// or holds a NUL byte.
	ErrLyricsInvalid = errors.New("music: the lyrics are not readable text")
	// ErrLyricsEmpty is returned by SaveLyrics for text with no words in it;
	// removing lyrics is ClearLyrics.
	ErrLyricsEmpty = errors.New("music: the lyrics are empty")
	// ErrNoLyricsFile is returned by ClearLyrics for a track with no .lrc
	// file beside it.
	ErrNoLyricsFile = errors.New("music: this song has no lyrics file")

	errLyricsReadOnly = errors.New("you can only view this folder")
)

// ParseLyricsText checks lyrics a person typed or pasted and reads them as
// FindLyrics would read the same text from a .lrc file: [mm:ss.xx] times make
// them synced, anything else is plain lines.
func ParseLyricsText(text string) (lines []LyricLine, synced bool, err error) {
	if len(text) > MaxLyricsBytes || strings.Count(text, "\n") >= maxLyricLines {
		return nil, false, ErrLyricsTooLong
	}
	if !utf8.ValidString(text) || strings.IndexByte(text, 0) >= 0 {
		return nil, false, ErrLyricsInvalid
	}
	lines, synced = parseLyrics(text)
	for _, line := range lines {
		if line.Text != "" {
			return lines, synced, nil
		}
	}
	return nil, false, ErrLyricsEmpty
}

// lyricsSidecars returns the .lrc files beside the track at relPath that
// exist: the lowercase name, then the name with the extension in capitals.
func lyricsSidecars(ctx context.Context, fsys vfs.VFS, relPath string) []string {
	base := strings.TrimSuffix(relPath, path.Ext(relPath))
	var found []string
	for _, name := range []string{base + ".lrc", base + ".LRC"} {
		if info, err := fsys.Stat(ctx, name); err == nil && !info.IsDir {
			found = append(found, name)
		}
	}
	return found
}

// SaveLyricsParams names the track whose lyrics to save and the text.
type SaveLyricsParams struct {
	Ctx context.Context
	// FS is the files namespace of the device holding the track.
	FS vfs.VFS
	// Serial is that device, empty for the internal drive.
	Serial string
	// RelPath is the track's path within FS; the caller has checked it is an
	// audio file the person may write.
	RelPath string
	// Text is the lyrics, plain or with LRC times.
	Text string
	// Writable reports whether the person may write a path in FS.
	Writable func(relPath string) bool
	// FileVersions snapshots an internal-drive lyrics file before it is
	// replaced; nil skips the snapshot.
	FileVersions *versions.Store
	// AuthorID is the person saving, recorded on the snapshot.
	AuthorID int64
}

// SaveLyrics writes a track's lyrics to the .lrc file beside it, replacing
// the one already there, and returns that file's path and the lyrics as
// FindLyrics now reads them. The audio file is never touched: a .lrc beside
// a track is read ahead of the track's own tags.
func SaveLyrics(params SaveLyricsParams) (string, *Lyrics, error) {
	lines, synced, err := ParseLyricsText(params.Text)
	if err != nil {
		return "", nil, err
	}
	sidecar := strings.TrimSuffix(params.RelPath, path.Ext(params.RelPath)) + ".lrc"
	exists := false
	if found := lyricsSidecars(params.Ctx, params.FS, params.RelPath); len(found) > 0 {
		sidecar, exists = found[0], true
	}
	if !params.Writable(sidecar) {
		return "", nil, errLyricsReadOnly
	}
	if exists && params.Serial == "" && params.FileVersions != nil {
		release := params.FileVersions.BeforeSave(versions.BeforeSaveParams{
			Ctx:      params.Ctx,
			FS:       params.FS,
			AuthorID: params.AuthorID,
			AllFiles: true,
			Force:    true,
		})(sidecar)
		defer release()
	}
	text := FormatLRC(lines, synced)
	if err := params.FS.Write(params.Ctx, sidecar, strings.NewReader(text), vfs.WriteOptions{
		ContentType:  "text/plain; charset=utf-8",
		ExpectedSize: int64(len(text)),
	}); err != nil {
		return "", nil, err
	}
	return sidecar, &Lyrics{Source: LyricsSourceLRC, Synced: synced, Lines: lines}, nil
}

// ClearLyricsParams names the track whose lyrics file to remove.
type ClearLyricsParams struct {
	Ctx context.Context
	// Registry resolves the device's files namespace, and FS is that
	// namespace.
	Registry vfs.Registry
	FS       vfs.VFS
	// Serial is the device, empty for the internal drive.
	Serial string
	// RelPath is the track's path within FS; the caller has checked it is an
	// audio file the person may write.
	RelPath string
	// Writable reports whether the person may write a path in FS.
	Writable func(relPath string) bool
	// TrashedBy is the person removing the lyrics.
	TrashedBy int64
}

// ClearLyrics moves the .lrc file beside a track to the trash and returns
// what it moved, for the caller to announce. Lyrics in the track's own tags
// or in a .txt beside it stay, and are what FindLyrics reads next.
func ClearLyrics(params ClearLyricsParams) (trash.TrashResult, []string, error) {
	sidecars := lyricsSidecars(params.Ctx, params.FS, params.RelPath)
	if len(sidecars) == 0 {
		return trash.TrashResult{}, nil, ErrNoLyricsFile
	}
	for _, sidecar := range sidecars {
		if !params.Writable(sidecar) {
			return trash.TrashResult{}, nil, errLyricsReadOnly
		}
	}
	trashed, err := trash.Trash(trash.TrashParams{
		Device:    trash.Device{Ctx: params.Ctx, Registry: params.Registry, Serial: params.Serial},
		Paths:     sidecars,
		TrashedBy: params.TrashedBy,
	})
	return trashed, sidecars, err
}

// saveLyricsRequest is the lyrics a person typed or pasted for one track.
type saveLyricsRequest struct {
	// Serial is the device holding the file, empty for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the file's path within the device's files namespace.
	RelPath string `json:"relPath"`
	// Text is the lyrics, one line per line: plain, or with a [mm:ss.xx]
	// time before each line.
	Text string `json:"text"`
}

// lyricsEditRouteOps are the operations of the routes that change a track's
// lyrics; routeOps takes them in.
var lyricsEditRouteOps = map[string]serverutil.OperationSpec{
	"PUT /music/lyrics": {
		Summary:         "Save a track's lyrics",
		Description:     "Writes lyrics a person typed or pasted to a .lrc file beside the audio file with the same name, replacing the one already there, and answers with them as GET /music/lyrics now would. The audio file is not touched: a .lrc beside a track is read ahead of the track's own tags and a .txt, so the saved lyrics are the ones shown from then on. text is read as a .lrc file is: a [mm:ss.xx] time before a line makes the lyrics synced, and text with no times is plain lines. It must be UTF-8 with at least one word, at most 256 KiB and fewer than 2000 lines. A lyrics file on the internal drive is kept in version history before it is replaced. Publishes an upload event for the lyrics file. Needs write access on the audio file and on the lyrics file (403 otherwise); 404 for a file the caller cannot read.",
		Tags:            []string{"music"},
		Request:         saveLyricsRequest{},
		RequestRequired: true,
		RequestDesc:     "The track and its lyrics",
		Response:        LyricsResponse{},
		Errors:          []int{400, 401, 403, 404, 413, 500},
	},
	"DELETE /music/lyrics": {
		Summary:     "Remove a track's lyrics file",
		Description: "Moves the .lrc file beside an audio file to the trash, where it can be restored from. Lyrics in the audio file's own tags or in a .txt beside it stay, and GET /music/lyrics answers with those next. Publishes trash_changed and a delete event for the lyrics file. Needs write access on the audio file and on the lyrics file (403 otherwise); 404 for a file the caller cannot read or a track with no .lrc beside it.",
		Tags:        []string{"music"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "The audio file's path within the device's files namespace"},
			{Name: "serial", In: "query", Description: "The device holding the file; the internal drive when absent"},
		},
		ResponseStatus: http.StatusNoContent,
		Errors:         []int{400, 401, 403, 404, 500},
	},
}

// openTrackForEdit checks the caller may write the audio file at rawPath on
// serial, which must exist, or returns the response refusing it.
func (r *router) openTrackForEdit(c *gin.Context, serial, rawPath string) (openedTrack, *serverutil.Response) {
	relPath := accessutil.Canonical(rawPath)
	if relPath == "" {
		return openedTrack{}, serverutil.BadRequest(errors.New("relPath is required"))
	}
	if !isAudioPath(relPath) {
		return openedTrack{}, serverutil.BadRequest(ErrNotAudio)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return openedTrack{}, resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return openedTrack{}, resp
	}
	if resp := apiutil.CheckAccess(access, serial, relPath, accessutil.Read, errTrackNotFound); resp != nil {
		return openedTrack{}, resp
	}
	if !access.Check(serial, relPath, accessutil.Write).Allowed {
		return openedTrack{}, serverutil.Forbidden(errLyricsReadOnly)
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return openedTrack{}, serverutil.ErrorResponse(err)
	}
	info, err := fsys.Stat(c.Request.Context(), relPath)
	if err != nil {
		return openedTrack{}, trackError(err)
	}
	if info.IsDir {
		return openedTrack{}, serverutil.BadRequest(ErrNotAudio)
	}
	return openedTrack{fs: fsys, relPath: relPath, serial: serial, access: access}, nil
}

// lyricsEditError answers a SaveLyrics or ClearLyrics error.
func lyricsEditError(err error) *serverutil.Response {
	switch {
	case errors.Is(err, ErrLyricsTooLong):
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(err)
	case errors.Is(err, ErrLyricsInvalid), errors.Is(err, ErrLyricsEmpty):
		return serverutil.BadRequest(err)
	case errors.Is(err, errLyricsReadOnly):
		return serverutil.Forbidden(err)
	case errors.Is(err, ErrNoLyricsFile):
		return serverutil.NotFound(err)
	}
	return serverutil.InternalServerError(err)
}

func (r *router) saveLyrics(c *gin.Context) *serverutil.Response {
	// JSON escapes can make the body several times the text it carries.
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 8*MaxLyricsBytes)
	var req saveLyricsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
			return lyricsEditError(ErrLyricsTooLong)
		}
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	track, resp := r.openTrackForEdit(c, req.Serial, req.RelPath)
	if resp != nil {
		return resp
	}
	sidecar, lyrics, err := SaveLyrics(SaveLyricsParams{
		Ctx:     c.Request.Context(),
		FS:      track.fs,
		Serial:  track.serial,
		RelPath: track.relPath,
		Text:    req.Text,
		Writable: func(p string) bool {
			return track.access.Check(track.serial, p, accessutil.Write).Allowed
		},
		FileVersions: r.deps.FileVersions,
		AuthorID:     apiutil.OptionalCallerID(c),
	})
	if err != nil {
		return lyricsEditError(err)
	}
	r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: sidecar, DeviceSerial: track.serial})
	return serverutil.Ok().WithData(LyricsResponse{
		Lyrics:   lyrics,
		Editable: true,
		CanEmbed: CanWriteTags(track.relPath),
	})
}

func (r *router) deleteLyrics(c *gin.Context) *serverutil.Response {
	track, resp := r.openTrackForEdit(c, c.Query("serial"), c.Query("relPath"))
	if resp != nil {
		return resp
	}
	trashed, sidecars, err := ClearLyrics(ClearLyricsParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		FS:       track.fs,
		Serial:   track.serial,
		RelPath:  track.relPath,
		Writable: func(p string) bool {
			return track.access.Check(track.serial, p, accessutil.Write).Allowed
		},
		TrashedBy: track.access.Principal().UserID,
	})
	if len(sidecars) == 0 {
		return lyricsEditError(err)
	}
	// FinishDelete announces the delete and tidies what the trashed file
	// leaves behind, as every other delete does.
	if err := trash.FinishDelete(trash.FinishDeleteParams{
		Background: r.deps.Background,
		Database:   r.deps.Database,
		EventBus:   r.deps.EventBus,
		Serial:     track.serial,
		FilePaths:  sidecars,
		Trashed:    trashed,
		TrashErr:   err,
	}); err != nil {
		return lyricsEditError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
