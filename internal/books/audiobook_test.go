package books

// cspell:ignore ALBUMARTIST

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// minimalFLAC constructs a minimal valid FLAC byte slice with Vorbis comments,
// an optional embedded cover picture, and a 60-second duration at 44100 Hz.
func minimalFLAC(cover []byte, comments ...string) []byte {
	var out bytes.Buffer
	out.WriteString("fLaC")

	// STREAMINFO (34 bytes): 44100 Hz, 2646000 samples (60 s).
	si := make([]byte, 34)
	const rate = 44100
	const samples = 44100 * 60
	si[10] = byte(rate >> 12)
	si[11] = byte((rate >> 4) & 0xFF)
	si[12] = byte((rate & 0x0F) << 4)
	si[13] = byte((samples >> 32) & 0x0F)
	binary.BigEndian.PutUint32(si[14:18], uint32(samples))
	writeFLACBlock(&out, 0, false, si)

	// VORBIS_COMMENT.
	var vc bytes.Buffer
	_ = binary.Write(&vc, binary.LittleEndian, uint32(4))
	vc.WriteString("test")
	_ = binary.Write(&vc, binary.LittleEndian, uint32(len(comments)))
	for _, c := range comments {
		_ = binary.Write(&vc, binary.LittleEndian, uint32(len(c)))
		vc.WriteString(c)
	}
	writeFLACBlock(&out, 4, len(cover) == 0, vc.Bytes())

	// Optional PICTURE block (front cover).
	if len(cover) > 0 {
		var pic bytes.Buffer
		_ = binary.Write(&pic, binary.BigEndian, uint32(3))
		mime := "image/jpeg"
		_ = binary.Write(&pic, binary.BigEndian, uint32(len(mime)))
		pic.WriteString(mime)
		_ = binary.Write(&pic, binary.BigEndian, uint32(0)) // description
		pic.Write(make([]byte, 16))                         // dimensions
		_ = binary.Write(&pic, binary.BigEndian, uint32(len(cover)))
		pic.Write(cover)
		writeFLACBlock(&out, 6, true, pic.Bytes())
	}
	return out.Bytes()
}

func writeFLACBlock(out *bytes.Buffer, kind byte, last bool, body []byte) {
	b0 := kind & 0x7F
	if last {
		b0 |= 0x80
	}
	n := len(body)
	out.Write([]byte{b0, byte(n >> 16), byte(n >> 8), byte(n)})
	out.Write(body)
}

func TestAudiobooksInLibraryAndPlaybackProgress(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	embeddedCover := []byte("\xff\xd8\xff\xe0embedded-cover")
	folderCover := []byte("\xff\xd8\xff\xe0folder-cover")

	fsys := put(t, map[string][]byte{
		"Books/novel.epub":                 epub3(t),
		"Downloads/HailMary.m4b":           minimalFLAC(embeddedCover, "TITLE=Project Hail Mary", "ARTIST=Andy Weir", "DATE=2021"),
		"Audiobooks/Dune/Chapter 10.flac":  minimalFLAC(nil, "TITLE=Chapter 10", "ALBUM=Dune", "ALBUMARTIST=Frank Herbert", "DATE=1965"),
		"Audiobooks/Dune/Chapter 2.flac":   minimalFLAC(nil, "TITLE=Chapter 2", "ALBUM=Dune", "ALBUMARTIST=Frank Herbert", "DATE=1965"),
		"Audiobooks/Dune/Chapter 1.flac":   minimalFLAC(nil, "TITLE=Chapter 1", "ALBUM=Dune", "ALBUMARTIST=Frank Herbert", "DATE=1965"),
		"Audiobooks/Dune/cover.jpg":        folderCover,
		"Music/Band/Album/01 Track 1.flac": minimalFLAC(nil, "TITLE=Song", "ARTIST=Band", "ALBUM=Album", "GENRE=Rock"),
	})

	res, err := BackfillDevice(ctx, database.Db, fsys, "")
	if err != nil {
		t.Fatalf("BackfillDevice: %v", err)
	}
	if res.Indexed != 3 {
		t.Fatalf("BackfillDevice indexed = %d, want 3 (epub + m4b + folder audiobook); got %+v", res.Indexed, res)
	}

	got := rows(t, database)
	wantKeys := []string{":Audiobooks/Dune", ":Books/novel.epub", ":Downloads/HailMary.m4b"}
	if k := keys(got); !slices.Equal(k, wantKeys) {
		t.Fatalf("indexed keys = %v, want %v", k, wantKeys)
	}

	// Verify folder audiobook metadata & cover.
	dune := got[":Audiobooks/Dune"]
	if dune.Format != string(FormatAudiobook) || dune.Title != "Dune" || dune.Authors != `["Frank Herbert"]` || dune.CoverKind != string(CoverSidecar) || dune.CoverPath != "Audiobooks/Dune/cover.jpg" {
		t.Errorf("Dune row = %+v", dune)
	}
	if coverBytes, err := ReadCover(ctx, fsys, "Audiobooks/Dune", Cover{Kind: CoverKind(dune.CoverKind), Path: dune.CoverPath}); err != nil || !bytes.Equal(coverBytes, folderCover) {
		t.Errorf("ReadCover(Dune) = %q, %v; want folder cover", coverBytes, err)
	}

	// Verify single-file .m4b metadata & embedded cover.
	hm := got[":Downloads/HailMary.m4b"]
	if hm.Format != string(FormatAudiobook) || hm.Title != "Project Hail Mary" || hm.Authors != `["Andy Weir"]` || hm.CoverKind != string(CoverAudio) || hm.CoverPath != "Downloads/HailMary.m4b" {
		t.Errorf("HailMary row = %+v", hm)
	}
	if coverBytes, err := ReadCover(ctx, fsys, "Downloads/HailMary.m4b", Cover{Kind: CoverKind(hm.CoverKind), Path: hm.CoverPath}); err != nil || !bytes.Equal(coverBytes, embeddedCover) {
		t.Errorf("ReadCover(HailMary) = %q, %v; want embedded cover", coverBytes, err)
	}

	// Record playback_state for Dune (in progress: 50%) and HailMary (finished).
	now := time.Now().UTC().Truncate(time.Second)
	if err := database.Queries.UpsertPlaybackState(ctx, db.UpsertPlaybackStateParams{
		UserID: 7, DeviceSerial: "", RelPath: "Audiobooks/Dune",
		PositionMs: 90_000, DurationMs: 180_000, Watched: false, UpdatedAt: now,
	}); err != nil {
		t.Fatalf("UpsertPlaybackState(Dune): %v", err)
	}
	if err := database.Queries.UpsertPlaybackState(ctx, db.UpsertPlaybackStateParams{
		UserID: 7, DeviceSerial: "", RelPath: "Downloads/HailMary.m4b",
		PositionMs: 0, DurationMs: 60_000, Watched: true, UpdatedAt: now.Add(-time.Minute),
	}); err != nil {
		t.Fatalf("UpsertPlaybackState(HailMary): %v", err)
	}

	loaded, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.Principal{UserID: 7, IsAdmin: true}})
	if err != nil {
		t.Fatalf("accessutil.Load: %v", err)
	}
	admin := loaded.Access

	// Format filter: audiobook returns only Dune and HailMary, with playback progress.
	listed, err := ListLibrary(ctx, ListLibraryParams{
		DB: database.Db, Access: admin, Serials: []string{""}, Format: FormatAudiobook, Sort: SortRecent,
	})
	if err != nil {
		t.Fatalf("ListLibrary(audiobook): %v", err)
	}
	if len(listed.Books) != 2 || listed.Books[0].RelPath != "Audiobooks/Dune" || listed.Books[1].RelPath != "Downloads/HailMary.m4b" {
		t.Fatalf("recent audiobooks = %+v, want [Dune, HailMary]", listed.Books)
	}
	if listed.Books[0].Progress != 0.5 || listed.Books[0].Finished || listed.Books[0].LastRead.IsZero() {
		t.Errorf("Dune state = progress=%v finished=%v lastRead=%v", listed.Books[0].Progress, listed.Books[0].Finished, listed.Books[0].LastRead)
	}
	if listed.Books[1].Progress != 1.0 || !listed.Books[1].Finished {
		t.Errorf("HailMary state = progress=%v finished=%v", listed.Books[1].Progress, listed.Books[1].Finished)
	}

	// Status filter: reading returns Dune; finished returns HailMary; unread returns novel.epub.
	for status, wantPath := range map[Status]string{
		StatusReading:  "Audiobooks/Dune",
		StatusFinished: "Downloads/HailMary.m4b",
		StatusUnread:   "Books/novel.epub",
	} {
		res, err := ListLibrary(ctx, ListLibraryParams{
			DB: database.Db, Access: admin, Serials: []string{""}, Status: status,
		})
		if err != nil {
			t.Fatalf("ListLibrary(status=%s): %v", status, err)
		}
		if len(res.Books) != 1 || res.Books[0].RelPath != wantPath {
			t.Errorf("status=%s got %+v, want [%s]", status, res.Books, wantPath)
		}
	}

	// HTTP route GET /books?format=audiobook returns folder audiobook with type="folder".
	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal {
			return accessutil.Principal{UserID: 7, IsAdmin: true}
		}),
		testkit.WithRouter(NewRouter(Deps{Database: database, VFSRegistry: reg})),
	)
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/api/v1/books?format=audiobook", nil)
	engine.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /books?format=audiobook = %d %s", w.Code, w.Body.String())
	}
	var booksResp []BookJSON
	if err := json.Unmarshal(w.Body.Bytes(), &booksResp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if len(booksResp) != 2 {
		t.Fatalf("got %d audiobooks, want 2", len(booksResp))
	}
	var foundFolder bool
	for _, b := range booksResp {
		if b.RelPath == "Audiobooks/Dune" {
			foundFolder = true
			if b.Type != "folder" || b.Format != "audiobook" || !b.HasCover {
				t.Errorf("folder BookJSON = %+v, want type=folder format=audiobook hasCover=true", b)
			}
		}
	}
	if !foundFolder {
		t.Errorf("missing Audiobooks/Dune in response: %+v", booksResp)
	}
}
