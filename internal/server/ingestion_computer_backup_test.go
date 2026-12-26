package server

import (
	"bytes"
	"context"
	"path"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

const computerBackupDir = "users/bob/Computer backup"

// computerBackupFixture drives file_index, content search and both libraries
// for one device, as the server's own pipeline does.
type computerBackupFixture struct {
	serial   string
	database *db.DatabaseSqlc
	fsys     vfs.VFS
	index    *indexutil.FileIndex
	pipeline *indexutil.Pipeline
	events   <-chan eventbus.Event
}

func newComputerBackupFixture(t *testing.T, serial string) *computerBackupFixture {
	t.Helper()
	database := dbtest.NewDB(t)
	registry := vfs.NewRegistry()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(serial))
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace(serial)}, fsys); err != nil {
		t.Fatal(err)
	}
	bus := eventbus.New()
	deps := NewDeps()
	deps.Database, deps.EventBus, deps.VFSRegistry = database, bus, registry
	musicExt := newMusicExtractor(deps, database.Db)
	booksExt := newBookExtractor(bus, database.Db, registry)
	musicExt.changes.delay, booksExt.changes.delay = 10*time.Millisecond, 10*time.Millisecond
	t.Cleanup(musicExt.stop)
	t.Cleanup(booksExt.changes.stop)
	index := indexutil.NewFileIndex(database)
	events, unsub := bus.Subscribe("test")
	t.Cleanup(unsub)
	return &computerBackupFixture{
		serial: serial, database: database, fsys: fsys, index: index, events: events,
		pipeline: indexutil.NewPipeline(indexutil.PipelineParams{
			Index: index, Registry: registry,
			Extractors: []indexutil.Extractor{newContentExtractor(database.Db), musicExt, booksExt},
		}),
	}
}

func (f *computerBackupFixture) write(t *testing.T, p string, data []byte) {
	t.Helper()
	ctx := context.Background()
	if err := f.fsys.MkdirAll(ctx, path.Dir(p)); err != nil {
		t.Fatal(err)
	}
	if err := f.fsys.Write(ctx, p, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
}

func (f *computerBackupFixture) upload(t *testing.T, p string, data []byte) {
	t.Helper()
	f.write(t, p, data)
	f.pipeline.HandleEvent(context.Background(), eventbus.Event{Kind: eventbus.EventUpload, DeviceSerial: f.serial, Path: p})
}

func (f *computerBackupFixture) move(t *testing.T, from, to string) {
	t.Helper()
	ctx := context.Background()
	if err := f.fsys.MkdirAll(ctx, path.Dir(to)); err != nil {
		t.Fatal(err)
	}
	if err := f.fsys.Move(ctx, from, to); err != nil {
		t.Fatal(err)
	}
	f.pipeline.HandleEvent(ctx, eventbus.Event{Kind: eventbus.EventMove, DeviceSerial: f.serial, Path: from, NewPath: to})
}

// expect checks what each library holds.
func (f *computerBackupFixture) expect(t *testing.T, step string, wantBooks, wantTracks []string) {
	t.Helper()
	ctx := context.Background()
	stored, err := f.database.Queries.ListBookScanStates(ctx, f.serial)
	if err != nil {
		t.Fatal(err)
	}
	gotBooks := []string{}
	for _, row := range stored {
		gotBooks = append(gotBooks, row.RelPath)
	}
	tracks, err := f.database.Queries.ListMusicTrackScanStates(ctx, f.serial)
	if err != nil {
		t.Fatal(err)
	}
	gotTracks := []string{}
	for _, row := range tracks {
		gotTracks = append(gotTracks, row.RelPath)
	}
	for _, c := range []struct {
		library   string
		got, want []string
	}{{"books", gotBooks, wantBooks}, {"music", gotTracks, wantTracks}} {
		slices.Sort(c.got)
		slices.Sort(c.want)
		if !slices.Equal(c.got, c.want) {
			t.Errorf("%s: %s = %v, want %v", step, c.library, c.got, c.want)
		}
	}
}

// expectChanges waits for each library to announce that it changed.
func (f *computerBackupFixture) expectChanges(t *testing.T, step string) {
	t.Helper()
	want := map[eventbus.EventKind]bool{eventbus.EventBookLibraryChanged: true, eventbus.EventMusicLibraryChanged: true}
	timeout := time.After(2 * time.Second)
	for len(want) > 0 {
		select {
		case evt := <-f.events:
			if evt.DeviceSerial == f.serial {
				delete(want, evt.Kind)
			}
		case <-timeout:
			t.Fatalf("%s: no event for %v", step, want)
		}
	}
}

func onBothDrives(t *testing.T, run func(t *testing.T, f *computerBackupFixture)) {
	t.Setenv("HOME", t.TempDir())
	for name, serial := range map[string]string{"built-in": "", "usb": "USB-1"} {
		t.Run(name, func(t *testing.T) { run(t, newComputerBackupFixture(t, serial)) })
	}
}

// TestComputerBackup_LeftOutOfLibraries proves a backed-up book, song and
// audiobook are in Files and search but not in Books or Music, whether they
// arrive as uploads or a scan finds them, and that a folder of that name
// anywhere else is not left out (#5586).
func TestComputerBackup_LeftOutOfLibraries(t *testing.T) {
	onBothDrives(t, func(t *testing.T, f *computerBackupFixture) {
		ctx := context.Background()
		backedUp := []string{
			computerBackupDir + "/laptop/Downloads/invoice.pdf",
			computerBackupDir + "/laptop/Music/song.flac",
			computerBackupDir + "/laptop/Audiobooks/Dune/01.flac",
			computerBackupDir + "/laptop/Downloads/novel.m4b",
			computerBackupDir + "/laptop/Documents/letter.txt",
		}
		for _, p := range backedUp {
			data := flacTrack("Backed up")
			switch path.Ext(p) {
			case ".pdf":
				data = bookPDF("Invoice")
			case ".txt":
				data = []byte("dear landlord")
			}
			f.upload(t, p, data)
		}
		elsewhere := "users/bob/Documents/Computer backup/"
		f.upload(t, elsewhere+"manual.pdf", bookPDF("Manual"))
		f.upload(t, elsewhere+"tune.flac", flacTrack("Tune"))
		wantBooks, wantTracks := []string{elsewhere + "manual.pdf"}, []string{elsewhere + "tune.flac"}
		f.expect(t, "after upload", wantBooks, wantTracks)

		// Rows from before this rule go at the next scan.
		if err := f.database.Queries.UpsertBook(ctx, db.UpsertBookParams{
			DeviceSerial: f.serial, RelPath: backedUp[0], Format: "pdf", Title: "Invoice", Authors: "[]", Identifiers: "[]",
		}); err != nil {
			t.Fatal(err)
		}
		if _, err := f.database.Queries.UpsertMusicTrack(ctx, db.UpsertMusicTrackParams{
			Serial: f.serial, RelPath: backedUp[1], Title: "Song", AlbumKey: "k",
		}); err != nil {
			t.Fatal(err)
		}
		f.pipeline.HandleEvent(ctx, eventbus.Event{Kind: eventbus.EventResync})
		f.expect(t, "after scan", wantBooks, wantTracks)

		indexed := map[string]bool{}
		f.index.SearchEach("", map[string]bool{f.serial: true}, func(file indexutil.IndexedFile) bool {
			indexed[file.RelPath] = true
			return true
		})
		for _, p := range backedUp {
			if !indexed[p] {
				t.Errorf("%s is not in the file index", p)
			}
		}
		hits, err := searchutil.Search(ctx, f.database.Db, "landlord", 10)
		if err != nil || len(hits) != 1 {
			t.Errorf("content search = %v, %v; want the backed-up letter", hits, err)
		}

		// A drive whose first scan has not finished lists its books from its
		// files.
		for name, index := range map[string]*indexutil.FileIndex{"walk": nil, "index": f.index} {
			found, err := books.FindBooks(ctx, books.FindBooksParams{FS: f.fsys, Index: index, Serial: f.serial})
			if err != nil {
				t.Fatal(err)
			}
			if len(found.Books) != 1 || found.Books[0].Path != wantBooks[0] {
				t.Errorf("FindBooks by %s = %v, want %v", name, found.Books, wantBooks)
			}
		}
	})
}

// TestComputerBackup_MovesUpdateLibraries moves files, then the folder that
// holds them, out of and into the backup folder.
func TestComputerBackup_MovesUpdateLibraries(t *testing.T) {
	onBothDrives(t, func(t *testing.T, f *computerBackupFixture) {
		const (
			inside  = computerBackupDir + "/laptop/Stuff"
			outside = "users/bob/Stuff"
		)
		f.upload(t, inside+"/a.pdf", bookPDF("A"))
		f.upload(t, inside+"/deep/song.flac", flacTrack("Song"))
		f.expect(t, "backed up", nil, nil)

		f.move(t, inside+"/a.pdf", outside+"/a.pdf")
		f.move(t, inside+"/deep/song.flac", outside+"/deep/song.flac")
		f.expect(t, "files out", []string{outside + "/a.pdf"}, []string{outside + "/deep/song.flac"})
		f.expectChanges(t, "files out")

		f.move(t, outside+"/a.pdf", inside+"/a.pdf")
		f.move(t, outside+"/deep/song.flac", inside+"/deep/song.flac")
		f.expect(t, "files in", nil, nil)
		f.expectChanges(t, "files in")

		f.move(t, inside, "users/bob/Moved")
		f.expect(t, "folder out", []string{"users/bob/Moved/a.pdf"}, []string{"users/bob/Moved/deep/song.flac"})
		f.expectChanges(t, "folder out")

		f.move(t, "users/bob/Moved", computerBackupDir+"/laptop/Back")
		f.expect(t, "folder in", nil, nil)
		f.expectChanges(t, "folder in")
	})
}
