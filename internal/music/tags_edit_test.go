package music

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type tagEditHarness struct {
	engine   *gin.Engine
	database *db.DatabaseSqlc
	store    testkit.Storage
	versions *versions.Store
	bus      *eventbus.Bus
	caller   *accessutil.Principal
	admin    accessutil.Principal
	owner    accessutil.Principal
	reader   accessutil.Principal
	stranger accessutil.Principal
}

func newTagEditHarness(t *testing.T) tagEditHarness {
	t.Helper()
	ctx := context.Background()
	store := testkit.NewSystemStorage(t)
	database := dbtest.NewDB(t)
	adminUser := testkit.CreateUser(t, database, "admin")
	if _, err := database.Queries.PromoteToAdmin(ctx, "admin"); err != nil {
		t.Fatal(err)
	}
	ownerUser := testkit.CreateUser(t, database, "owner")
	readerUser := testkit.CreateUser(t, database, "reader")
	strangerUser := testkit.CreateUser(t, database, "stranger")

	testkit.GrantPathAccess(t, database, ownerUser.ID, "albums", accessutil.Owner)
	testkit.GrantPathAccess(t, database, readerUser.ID, "albums", accessutil.Read)

	vs := versions.NewStore(versions.NewStoreParams{})
	bus := eventbus.New()
	caller := &accessutil.Principal{UserID: adminUser.ID, IsAdmin: true}

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *caller }),
		testkit.WithRouter(NewRouter(Deps{
			Database:     database,
			EventBus:     bus,
			FileVersions: vs,
			Storage:      store.Service,
			VFSRegistry:  store.Registry,
		})),
	)

	return tagEditHarness{
		engine:   engine,
		database: database,
		store:    store,
		versions: vs,
		bus:      bus,
		caller:   caller,
		admin:    accessutil.Principal{UserID: adminUser.ID, IsAdmin: true},
		owner:    accessutil.Principal{UserID: ownerUser.ID},
		reader:   accessutil.Principal{UserID: readerUser.ID},
		stranger: accessutil.Principal{UserID: strangerUser.ID},
	}
}

func (h tagEditHarness) writeAudio(t *testing.T, relPath string, data []byte) {
	t.Helper()
	ctx := context.Background()
	if err := h.store.Files.Write(ctx, relPath, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatalf("write %s: %v", relPath, err)
	}
	if _, err := IndexTrack(IndexTrackParams{
		Ctx:     ctx,
		DB:      h.database.Db,
		FS:      h.store.Files,
		RelPath: relPath,
	}); err != nil {
		t.Fatalf("index %s: %v", relPath, err)
	}
}

func (h tagEditHarness) readFile(t *testing.T, relPath string) []byte {
	t.Helper()
	f, err := h.store.Files.Open(context.Background(), relPath)
	if err != nil {
		t.Fatalf("open %s: %v", relPath, err)
	}
	defer func() { _ = f.Close() }()
	b, err := io.ReadAll(f)
	if err != nil {
		t.Fatalf("read %s: %v", relPath, err)
	}
	return b
}

func (h tagEditHarness) doJSON(t *testing.T, method, url string, body any, out any) int {
	t.Helper()
	var reqBody io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatalf("marshal: %v", err)
		}
		reqBody = bytes.NewReader(raw)
	}
	req := httptest.NewRequest(method, url, reqBody)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	if w.Code >= 200 && w.Code < 300 && out != nil {
		if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
			t.Fatalf("decode %s: %v", w.Body.String(), err)
		}
	}
	return w.Code
}

func TestEditSingleTrackReindexesPublishesAndSnapshots(t *testing.T) {
	h := newTagEditHarness(t)
	orig := cat(
		id3v23(
			id3Text("TIT2", "Original Song"),
			id3Text("TPE1", "Old Artist"),
			id3Text("TALB", "Old Album"),
			id3Text("TCON", "Rock"),
			id3APIC(3, "image/jpeg", fakeJPEG(7)),
		),
		mp3Frames(3, 80),
	)
	h.writeAudio(t, "albums/song.mp3", orig)

	// Subscribe to event bus to confirm music_library_changed fires.
	events, unsub := h.bus.Subscribe("test-tag-edit")
	defer unsub()

	// GET /api/v0/music/tags reads live tags and reports editable=true.
	var readGot TrackTags
	if code := h.doJSON(t, http.MethodGet, "/api/v0/music/tags?relPath=albums/song.mp3", nil, &readGot); code != http.StatusOK {
		t.Fatalf("GET /music/tags = %d, want 200", code)
	}
	if !readGot.Editable || readGot.Title != "Original Song" || readGot.Artist != "Old Artist" || readGot.Album != "Old Album" {
		t.Fatalf("GET /music/tags = %+v", readGot)
	}

	// PATCH album and artist as the non-admin file owner.
	*h.caller = h.owner
	var patchGot UpdateTagsResponse
	code := h.doJSON(t, http.MethodPatch, "/api/v0/music/tags", map[string]any{
		"tracks": []map[string]string{{"serial": "", "relPath": "albums/song.mp3"}},
		"artist": "Miles Davis",
		"album":  "Kind of Blue",
	}, &patchGot)
	if code != http.StatusOK {
		t.Fatalf("PATCH /music/tags = %d, want 200", code)
	}
	if len(patchGot.Updated) != 1 || patchGot.Updated[0].Artist != "Miles Davis" || patchGot.Updated[0].Album != "Kind of Blue" || patchGot.Updated[0].Title != "Original Song" {
		t.Fatalf("PATCH updated = %+v", patchGot.Updated)
	}

	// Confirm music_library_changed event was published.
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventMusicLibraryChanged || evt.DeviceSerial != "" {
			t.Fatalf("unexpected event: %+v", evt)
		}
	case <-time.After(time.Second):
		t.Fatalf("expected music_library_changed event")
	}

	// Confirm the library regrouped under the new album and artist immediately without manual rescan.
	var albumsResp AlbumsResponse
	if code := h.doJSON(t, http.MethodGet, "/api/v0/music/albums?artist=Miles+Davis", nil, &albumsResp); code != http.StatusOK {
		t.Fatalf("GET /music/albums = %d", code)
	}
	if len(albumsResp.Albums) != 1 || albumsResp.Albums[0].Title != "Kind of Blue" {
		t.Fatalf("albums = %+v, want Kind of Blue under Miles Davis", albumsResp.Albums)
	}

	// Confirm a version snapshot was taken before the edit and can restore the exact original bytes.
	ctx := context.Background()
	listed, err := h.versions.List(versions.ListParams{Ctx: ctx, FS: h.store.Files, Path: "albums/song.mp3"})
	if err != nil {
		t.Fatalf("versions.List: %v", err)
	}
	if len(listed.Versions) != 1 {
		t.Fatalf("got %d versions, want 1", len(listed.Versions))
	}
	if _, err := h.versions.Restore(versions.RestoreParams{
		Ctx: ctx, FS: h.store.Files, Path: "albums/song.mp3", ID: listed.Versions[0].ID,
	}); err != nil {
		t.Fatalf("versions.Restore: %v", err)
	}
	restored := h.readFile(t, "albums/song.mp3")
	if !bytes.Equal(restored, orig) {
		t.Fatalf("restored bytes differ from original (%d vs %d bytes)", len(restored), len(orig))
	}
}

func TestAlbumWideEditUpdatesGenreAndLeavesTitlesAlone(t *testing.T) {
	h := newTagEditHarness(t)
	h.writeAudio(t, "albums/a/01.flac", flacFile(44100, 44100, flacBlock(4, false, vorbisComment(
		"TITLE=Track One", "ARTIST=Band", "ALBUM=Debut", "GENRE=Rock", "TRACKNUMBER=1",
	))))
	h.writeAudio(t, "albums/a/02.flac", flacFile(44100, 44100, flacBlock(4, false, vorbisComment(
		"TITLE=Track Two", "ARTIST=Band", "ALBUM=Debut", "GENRE=Pop", "TRACKNUMBER=2",
	))))

	var albumsResp AlbumsResponse
	if code := h.doJSON(t, http.MethodGet, "/api/v0/music/albums", nil, &albumsResp); code != http.StatusOK || len(albumsResp.Albums) != 1 {
		t.Fatalf("albums = %d %+v", code, albumsResp)
	}
	key := albumsResp.Albums[0].AlbumKey

	var patchGot UpdateTagsResponse
	code := h.doJSON(t, http.MethodPatch, "/api/v0/music/tags", map[string]any{
		"albumKey": key,
		"genre":    "Indie",
	}, &patchGot)
	if code != http.StatusOK {
		t.Fatalf("PATCH album = %d, want 200", code)
	}
	if len(patchGot.Updated) != 2 {
		t.Fatalf("updated %d tracks, want 2", len(patchGot.Updated))
	}
	if patchGot.Updated[0].Title != "Track One" || patchGot.Updated[0].Genre != "Indie" || patchGot.Updated[0].TrackNo != 1 {
		t.Errorf("track 1 = %+v", patchGot.Updated[0])
	}
	if patchGot.Updated[1].Title != "Track Two" || patchGot.Updated[1].Genre != "Indie" || patchGot.Updated[1].TrackNo != 2 {
		t.Errorf("track 2 = %+v", patchGot.Updated[1])
	}
}

func TestEditTagsAccessControlAndSafety(t *testing.T) {
	h := newTagEditHarness(t)
	mp3Bytes := corpus()["mp3"]
	wavBytes := corpus()["wav"]
	corruptBytes := []byte("ID3\x03\x00\x00\x00\x00\x00\x20CORRUPT_NOT_FRAMES")

	h.writeAudio(t, "albums/ok.mp3", mp3Bytes)
	h.writeAudio(t, "albums/uneditable.wav", wavBytes)
	h.writeAudio(t, "albums/bad.mp3", corruptBytes)

	// Read-only member gets 403 and file is untouched.
	*h.caller = h.reader
	if code := h.doJSON(t, http.MethodPatch, "/api/v0/music/tags", map[string]any{
		"tracks": []map[string]string{{"relPath": "albums/ok.mp3"}},
		"title":  "Hacked",
	}, nil); code != http.StatusForbidden {
		t.Errorf("reader PATCH = %d, want 403", code)
	}
	if !bytes.Equal(h.readFile(t, "albums/ok.mp3"), mp3Bytes) {
		t.Errorf("file modified after 403")
	}

	// Stranger gets 404.
	*h.caller = h.stranger
	if code := h.doJSON(t, http.MethodPatch, "/api/v0/music/tags", map[string]any{
		"tracks": []map[string]string{{"relPath": "albums/ok.mp3"}},
		"title":  "Hacked",
	}, nil); code != http.StatusNotFound {
		t.Errorf("stranger PATCH = %d, want 404", code)
	}

	// Unsupported WAV reports editable=false on GET and 400 on PATCH.
	*h.caller = h.admin
	var wavTags TrackTags
	if code := h.doJSON(t, http.MethodGet, "/api/v0/music/tags?relPath=albums/uneditable.wav", nil, &wavTags); code != http.StatusOK || wavTags.Editable {
		t.Errorf("WAV GET = %d editable=%v, want 200 editable=false", code, wavTags.Editable)
	}
	if code := h.doJSON(t, http.MethodPatch, "/api/v0/music/tags", map[string]any{
		"tracks": []map[string]string{{"relPath": "albums/uneditable.wav"}},
		"title":  "Nope",
	}, nil); code != http.StatusBadRequest {
		t.Errorf("WAV PATCH = %d, want 400", code)
	}
	if !bytes.Equal(h.readFile(t, "albums/uneditable.wav"), wavBytes) {
		t.Errorf("WAV modified on failure")
	}

	// Batch containing one good file and one corrupt file fails pre-flight and touches NEITHER file.
	if code := h.doJSON(t, http.MethodPatch, "/api/v0/music/tags", map[string]any{
		"tracks": []map[string]string{
			{"relPath": "albums/ok.mp3"},
			{"relPath": "albums/bad.mp3"},
		},
		"genre": "Jazz",
	}, nil); code != http.StatusUnprocessableEntity {
		t.Errorf("batch with corrupt track = %d, want 422", code)
	}
	if !bytes.Equal(h.readFile(t, "albums/ok.mp3"), mp3Bytes) {
		t.Errorf("first track modified despite second track failing pre-flight")
	}
	if !bytes.Equal(h.readFile(t, "albums/bad.mp3"), corruptBytes) {
		t.Errorf("corrupt track modified")
	}
}

func TestUpdateTracksTagsDryRunLeavesEverythingUntouched(t *testing.T) {
	h := newTagEditHarness(t)
	orig := corpus()["flac"]
	h.writeAudio(t, "albums/dry.flac", orig)

	events, unsub := h.bus.Subscribe("test-dry-run")
	defer unsub()

	loaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       context.Background(),
		Database:  h.database,
		Storage:   h.store.Service,
		Principal: h.admin,
	})
	if err != nil {
		t.Fatalf("accessutil.Load: %v", err)
	}
	res, err := UpdateTracksTags(UpdateTracksTagsParams{
		Ctx:          context.Background(),
		DB:           h.database.Db,
		Access:       loaded.Access,
		VFSRegistry:  h.store.Registry,
		FileVersions: h.versions,
		EventBus:     h.bus,
		Tracks:       []TrackRef{{RelPath: "albums/dry.flac"}},
		Patch:        TagPatch{Title: strPtr("Dry Run Title")},
		DryRun:       true,
	})
	if err != nil {
		t.Fatalf("DryRun UpdateTracksTags: %v", err)
	}
	if len(res.Updated) != 0 {
		t.Errorf("DryRun returned %d updated tracks, want 0", len(res.Updated))
	}
	if !bytes.Equal(h.readFile(t, "albums/dry.flac"), orig) {
		t.Errorf("DryRun modified file on disk")
	}
	listed, err := h.versions.List(versions.ListParams{Ctx: context.Background(), FS: h.store.Files, Path: "albums/dry.flac"})
	if err != nil || len(listed.Versions) != 0 {
		t.Errorf("DryRun created versions: %+v (err=%v)", listed.Versions, err)
	}
	select {
	case evt := <-events:
		t.Errorf("DryRun published event: %+v", evt)
	default:
	}
}
