package server

import (
	"bytes"
	"context"
	"encoding/binary"
	"path"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

const musicUSB = "USB-MUSIC"

// flacTrack is a FLAC file titled title: a STREAMINFO block for a three
// minute track and a Vorbis comment block.
func flacTrack(title string) []byte {
	const rate, seconds = 44100, 180
	info := make([]byte, 34)
	binary.BigEndian.PutUint64(info[10:18], uint64(rate)<<44|uint64(1)<<41|uint64(15)<<36|seconds*rate)
	comment := "TITLE=" + title
	vc := binary.LittleEndian.AppendUint32(nil, 4)
	vc = append(vc, "test"...)
	vc = binary.LittleEndian.AppendUint32(vc, 1)
	vc = binary.LittleEndian.AppendUint32(vc, uint32(len(comment)))
	vc = append(vc, comment...)
	block := func(typ byte, body []byte) []byte {
		return append([]byte{typ, byte(len(body) >> 16), byte(len(body) >> 8), byte(len(body))}, body...)
	}
	out := append([]byte("fLaC"), block(0, info)...)
	out = append(out, block(0x84, vc)...)
	return append(out, make([]byte, 64)...)
}

// countingVFS records each file Open reads, so a scan can show which files it reopened.
type countingVFS struct {
	vfs.VFS
	opened []string
}

func (c *countingVFS) Open(ctx context.Context, p string) (vfs.File, error) {
	c.opened = append(c.opened, p)
	return c.VFS.Open(ctx, p)
}

// musicFixture is an indexer over a fresh database, a bus and two in-memory
// devices: the internal drive and musicUSB.
type musicFixture struct {
	pipeline *indexutil.Pipeline
	music    *musicExtractor
	database *db.DatabaseSqlc
	bus      *eventbus.Bus
	registry vfs.Registry
	events   <-chan eventbus.Event
	devices  map[string]vfs.VFS
}

func newMusicFixture(t *testing.T) *musicFixture {
	t.Helper()
	database := dbtest.NewDB(t)
	bus := eventbus.New()
	registry := vfs.NewRegistry()
	devices := map[string]vfs.VFS{}
	for _, serial := range []string{"", musicUSB} {
		ns := vfs.FilesNamespace(serial)
		devices[serial] = vfstest.NewMemVFS(ns)
		if err := registry.Register(vfs.Namespace{ID: ns}, devices[serial]); err != nil {
			t.Fatal(err)
		}
	}
	jobs := jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: bus})
	deps := NewDeps()
	deps.Database = database
	deps.EventBus = bus
	deps.VFSRegistry = registry
	deps.JobQueue = jobs
	music := newMusicExtractor(deps, database.Db)
	music.changes.delay = 10 * time.Millisecond
	t.Cleanup(music.stop)
	pipeline := indexutil.NewPipeline(indexutil.PipelineParams{
		Index:      indexutil.NewFileIndex(database),
		Bus:        bus,
		Registry:   registry,
		Extractors: []indexutil.Extractor{music},
	})
	jobs.Register(jobutil.RegisterParams{Kind: musicRescanKind, Handler: music.rescanHandler()})
	events, unsub := bus.Subscribe("test")
	t.Cleanup(unsub)
	return &musicFixture{pipeline: pipeline, music: music, database: database, bus: bus, registry: registry, events: events, devices: devices}
}

func (f *musicFixture) handle(evt eventbus.Event) {
	f.pipeline.HandleEvent(context.Background(), evt)
}

// countOpens wraps each device so later reads are counted. Writes already made
// through the fixture stay visible, since the wrapper is the same filesystem.
func (f *musicFixture) countOpens(t *testing.T) map[string]*countingVFS {
	t.Helper()
	out := map[string]*countingVFS{}
	for serial, fsys := range f.devices {
		wrapped := &countingVFS{VFS: fsys}
		ns := vfs.FilesNamespace(serial)
		f.registry.Unregister(ns)
		if err := f.registry.Register(vfs.Namespace{ID: ns}, wrapped); err != nil {
			t.Fatal(err)
		}
		out[serial] = wrapped
	}
	return out
}

func (f *musicFixture) write(t *testing.T, serial, p string, data []byte) {
	t.Helper()
	ctx := context.Background()
	fsys := f.devices[serial]
	if err := fsys.MkdirAll(ctx, path.Dir(p)); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Write(ctx, p, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
}

// titles is every stored track's title, keyed by serial and path.
func (f *musicFixture) titles(t *testing.T) map[string]string {
	t.Helper()
	rows, err := f.database.Queries.ListMusicTracksAfter(context.Background(), db.ListMusicTracksAfterParams{Limit: 1 << 20})
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, row := range rows {
		out[row.Serial+":"+row.RelPath] = row.Title
	}
	return out
}

// wantTitles fails unless the library holds exactly want.
func (f *musicFixture) wantTitles(t *testing.T, want map[string]string) {
	t.Helper()
	got := f.titles(t)
	if len(got) != len(want) {
		t.Fatalf("library = %v, want %v", got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Fatalf("library = %v, want %v", got, want)
		}
	}
}

// nextLibraryChange waits for the next music_library_changed, skipping any
// other event.
func (f *musicFixture) nextLibraryChange(t *testing.T) eventbus.Event {
	t.Helper()
	timeout := time.After(5 * time.Second)
	for {
		select {
		case evt := <-f.events:
			if evt.Kind == eventbus.EventMusicLibraryChanged {
				return evt
			}
		case <-timeout:
			t.Fatal("no music_library_changed")
		}
	}
}

// noLibraryChange fails if a music_library_changed arrives within a while.
func (f *musicFixture) noLibraryChange(t *testing.T) {
	t.Helper()
	timeout := time.After(100 * time.Millisecond)
	for {
		select {
		case evt := <-f.events:
			if evt.Kind == eventbus.EventMusicLibraryChanged {
				t.Fatalf("unexpected %+v", evt)
			}
		case <-timeout:
			return
		}
	}
}

// TestMusicIndexerFollowsFileEvents walks one track through upload, move,
// a rename away from an audio name and back, and delete, and checks each step
// lands in the library and is announced for its device.
func TestMusicIndexerFollowsFileEvents(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, musicUSB, "Music/a.flac", flacTrack("Alpha"))

	f.handle(eventbus.Event{Kind: eventbus.EventUpload, Path: "Music/a.flac", DeviceSerial: musicUSB})
	f.wantTitles(t, map[string]string{musicUSB + ":Music/a.flac": "Alpha"})
	if evt := f.nextLibraryChange(t); evt.DeviceSerial != musicUSB || evt.Path != "" {
		t.Fatalf("event = %+v, want one for %s with no path", evt, musicUSB)
	}

	f.handle(eventbus.Event{Kind: eventbus.EventMove, Path: "Music", NewPath: "Albums", DeviceSerial: musicUSB})
	f.wantTitles(t, map[string]string{musicUSB + ":Albums/a.flac": "Alpha"})
	f.nextLibraryChange(t)

	f.handle(eventbus.Event{Kind: eventbus.EventMove, Path: "Albums/a.flac", NewPath: "Albums/a.txt", DeviceSerial: musicUSB})
	f.wantTitles(t, map[string]string{})
	f.nextLibraryChange(t)

	// The file is read again under its audio name, since no row moved.
	f.write(t, musicUSB, "Albums/a.flac", flacTrack("Alpha"))
	f.handle(eventbus.Event{Kind: eventbus.EventMove, Path: "Albums/a.txt", NewPath: "Albums/a.flac", DeviceSerial: musicUSB})
	f.wantTitles(t, map[string]string{musicUSB + ":Albums/a.flac": "Alpha"})
	f.nextLibraryChange(t)

	f.handle(eventbus.Event{Kind: eventbus.EventDelete, Path: "Albums", DeviceSerial: musicUSB})
	f.wantTitles(t, map[string]string{})
	f.nextLibraryChange(t)
}

// TestMusicIndexerFollowsRenameIntoAndOutOfAudio drops the library row when
// song.mp3 is renamed to notes.txt, without opening the file, and indexes
// the renamed file when notes.txt is renamed to song.mp3. A move rewrites a
// path without reading it; crossing the audio boundary is a second step.
func TestMusicIndexerFollowsRenameIntoAndOutOfAudio(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, "", "song.mp3", flacTrack("Alpha"))
	f.handle(eventbus.Event{Kind: eventbus.EventUpload, Path: "song.mp3"})
	f.wantTitles(t, map[string]string{":song.mp3": "Alpha"})
	f.nextLibraryChange(t)

	opens := f.countOpens(t)
	ctx := context.Background()
	if err := f.devices[""].Move(ctx, "song.mp3", "notes.txt"); err != nil {
		t.Fatal(err)
	}
	f.handle(eventbus.Event{Kind: eventbus.EventMove, Path: "song.mp3", NewPath: "notes.txt"})
	f.wantTitles(t, map[string]string{})
	f.nextLibraryChange(t)
	if len(opens[""].opened) != 0 {
		t.Fatalf("opened = %v, want nothing while renaming out of audio", opens[""].opened)
	}

	if err := f.devices[""].Move(ctx, "notes.txt", "song.mp3"); err != nil {
		t.Fatal(err)
	}
	f.handle(eventbus.Event{Kind: eventbus.EventMove, Path: "notes.txt", NewPath: "song.mp3"})
	f.wantTitles(t, map[string]string{":song.mp3": "Alpha"})
	f.nextLibraryChange(t)
	if got := opens[""].opened; len(got) != 1 || got[0] != "song.mp3" {
		t.Fatalf("opened = %v, want song.mp3", got)
	}
}

// TestMusicIndexerIgnoresNonAudio writes no row and announces nothing for a
// file that is not audio.
func TestMusicIndexerIgnoresNonAudio(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, "", "notes.txt", []byte("hello"))
	f.handle(eventbus.Event{Kind: eventbus.EventUpload, Path: "notes.txt"})
	f.wantTitles(t, map[string]string{})
	f.noLibraryChange(t)
}

// TestMusicIndexerFolderUploadIndexesFolderDirectly reads every track under
// an uploaded folder during the pipeline's single walk, and leaves a folder
// with no audio alone.
func TestMusicIndexerFolderUploadBackfillsItsDevice(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, "", "Photos/beach.jpg", []byte("jpeg"))
	f.handle(eventbus.Event{Kind: eventbus.EventUpload, Path: "Photos"})
	f.wantTitles(t, map[string]string{})
	f.noLibraryChange(t)

	f.write(t, "", "Albums/One/a.flac", flacTrack("Alpha"))
	f.write(t, "", "Albums/One/b.flac", flacTrack("Bravo"))
	f.handle(eventbus.Event{Kind: eventbus.EventUpload, Path: ""})
	f.handle(eventbus.Event{Kind: eventbus.EventNewFolder, Path: "Albums/One"})
	f.wantTitles(t, map[string]string{":Albums/One/a.flac": "Alpha", ":Albums/One/b.flac": "Bravo"})
	if evt := f.nextLibraryChange(t); evt.DeviceSerial != "" {
		t.Fatalf("event = %+v, want the internal drive's", evt)
	}
}

// TestMusicIndexerFolderUploadIndexesOnlyAudioUnderIt uploads a folder that
// mixes audio, nested audio and other files on a drive, and checks every
// audio file under it is indexed, nothing else is, and audio on another
// device, which the event did not touch, is left unread.
func TestMusicIndexerFolderUploadIndexesOnlyAudioUnderIt(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, musicUSB, "Mix/a.flac", flacTrack("Alpha"))
	f.write(t, musicUSB, "Mix/Disc2/deep/b.flac", flacTrack("Bravo"))
	f.write(t, musicUSB, "Mix/cover.jpg", []byte("jpeg"))
	f.write(t, musicUSB, "Mix/Disc2/notes.txt", []byte("liner notes"))
	f.write(t, "", "Elsewhere/c.flac", flacTrack("Charlie"))

	f.handle(eventbus.Event{Kind: eventbus.EventUpload, DeviceSerial: musicUSB, Path: "Mix"})
	f.wantTitles(t, map[string]string{
		musicUSB + ":Mix/a.flac":            "Alpha",
		musicUSB + ":Mix/Disc2/deep/b.flac": "Bravo",
	})
	if evt := f.nextLibraryChange(t); evt.DeviceSerial != musicUSB {
		t.Fatalf("event = %+v, want the drive's", evt)
	}
}

// TestMusicIndexerSkipsADeviceItCannotRead sends upload, folder, delete and
// move events for a serial with no files namespace: nothing is opened, no row
// is written, and nothing is announced.
func TestMusicIndexerSkipsADeviceItCannotRead(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, "", "kept.flac", flacTrack("Kept"))
	f.handle(eventbus.Event{Kind: eventbus.EventUpload, DeviceSerial: "", Path: "kept.flac"})
	f.nextLibraryChange(t)
	opens := f.countOpens(t)

	const gone = "unplugged"
	for _, evt := range []eventbus.Event{
		{Kind: eventbus.EventUpload, DeviceSerial: gone, Path: "a.flac"},
		{Kind: eventbus.EventNewFolder, DeviceSerial: gone, Path: "Mix"},
		{Kind: eventbus.EventDelete, DeviceSerial: gone, Path: "a.flac"},
		{Kind: eventbus.EventMove, DeviceSerial: gone, Path: "a.flac", NewPath: "b.flac"},
	} {
		f.handle(evt)
	}

	for serial, fsys := range opens {
		if len(fsys.opened) != 0 {
			t.Fatalf("device %q opened %v, want no reads", serial, fsys.opened)
		}
	}
	f.wantTitles(t, map[string]string{":kept.flac": "Kept"})
	f.noLibraryChange(t)
}

// TestMusicIndexerRunLoop drives the unified pipeline through the bus: a folder
// upload indexes its audio, and a resync reconciles every device.
func TestMusicIndexerRunLoop(t *testing.T) {
	f := newMusicFixture(t)
	// A row exists, so startup runs the pass in place rather than queueing
	// the first scan.
	f.write(t, musicUSB, "old.flac", flacTrack("Old"))
	f.handle(eventbus.Event{Kind: eventbus.EventUpload, Path: "old.flac", DeviceSerial: musicUSB})
	f.nextLibraryChange(t)

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		f.pipeline.Run(ctx)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
	})

	f.write(t, "", "Albums/a.flac", flacTrack("Alpha"))
	// Wait for the subscription before publishing.
	deadline := time.Now().Add(5 * time.Second)
	for {
		f.bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "Albums"})
		if _, ok := f.titles(t)[":Albums/a.flac"]; ok {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("folder upload never indexed")
		}
		time.Sleep(20 * time.Millisecond)
	}

	if err := f.devices[musicUSB].Delete(context.Background(), "old.flac", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	f.bus.Publish(eventbus.Event{Kind: eventbus.EventResync})
	for time.Now().Before(deadline) {
		if _, ok := f.titles(t)[musicUSB+":old.flac"]; !ok {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("resync never dropped the deleted file's row")
}

// TestMusicIndexerSyncDevices drops the rows of a drive that went away and
// backfills one that appeared.
func TestMusicIndexerSyncDevices(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, musicUSB, "a.flac", flacTrack("Alpha"))
	f.handle(eventbus.Event{Kind: eventbus.EventResync})
	f.wantTitles(t, map[string]string{musicUSB + ":a.flac": "Alpha"})
	f.nextLibraryChange(t)

	f.registry.Unregister(vfs.FilesNamespace(musicUSB))
	f.pipeline.SyncDevices(context.Background())
	f.wantTitles(t, map[string]string{})
	if evt := f.nextLibraryChange(t); evt.DeviceSerial != musicUSB {
		t.Fatalf("event = %+v, want %s's", evt, musicUSB)
	}

	if err := f.registry.Register(vfs.Namespace{ID: vfs.FilesNamespace(musicUSB)}, f.devices[musicUSB]); err != nil {
		t.Fatal(err)
	}
	f.pipeline.SyncDevices(context.Background())
	f.wantTitles(t, map[string]string{musicUSB + ":a.flac": "Alpha"})
}

// TestMusicIndexerFirstStartQueuesTheScan queues music_rescan when the
// library is empty and no scan is on record, and not again once one is.
func TestMusicIndexerFirstStartQueuesTheScan(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, "", "a.flac", flacTrack("Alpha"))
	f.pipeline.Startup(context.Background())
	listed, err := f.music.jobs.List(context.Background(), jobutil.ListParams{Kinds: []string{musicRescanKind}})
	if err != nil {
		t.Fatal(err)
	}
	if len(listed.Jobs) != 1 {
		t.Fatalf("jobs = %+v, want one queued scan", listed.Jobs)
	}
	// The job reads the files, not startup.
	f.wantTitles(t, map[string]string{})
	if f.music.firstStart(context.Background()) {
		t.Fatal("firstStart with a scan on record")
	}
}

// TestMusicIndexerStartupBackfillsAScannedLibrary runs the incremental pass
// in place once the library has rows.
func TestMusicIndexerStartupBackfillsAScannedLibrary(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, "", "a.flac", flacTrack("Alpha"))
	f.handle(eventbus.Event{Kind: eventbus.EventUpload, Path: "a.flac"})
	f.write(t, "", "b.flac", flacTrack("Bravo"))
	f.pipeline.Startup(context.Background())
	f.wantTitles(t, map[string]string{":a.flac": "Alpha", ":b.flac": "Bravo"})
	listed, err := f.music.jobs.List(context.Background(), jobutil.ListParams{Kinds: []string{musicRescanKind}})
	if err != nil {
		t.Fatal(err)
	}
	if len(listed.Jobs) != 0 {
		t.Fatalf("jobs = %+v, want none", listed.Jobs)
	}
}

// TestMusicRescanJob scans every device, reports progress up to done, and
// announces each device as it finishes, even one with nothing new.
func TestMusicRescanJob(t *testing.T) {
	f := newMusicFixture(t)
	f.write(t, "", "a.flac", flacTrack("Alpha"))
	f.write(t, musicUSB, "b.flac", flacTrack("Bravo"))
	var progress []float64
	run := f.music.rescanHandler().Run
	if err := run(context.Background(), []byte("{}"), func(p float64) { progress = append(progress, p) }); err != nil {
		t.Fatal(err)
	}
	f.wantTitles(t, map[string]string{":a.flac": "Alpha", musicUSB + ":b.flac": "Bravo"})
	if len(progress) == 0 || progress[len(progress)-1] >= 1 {
		t.Fatalf("progress = %v, want steps held below 1", progress)
	}
	for _, want := range []string{"", musicUSB} {
		if evt := f.nextLibraryChange(t); evt.DeviceSerial != want {
			t.Fatalf("event = %+v, want %q's", evt, want)
		}
	}

	// A second scan changes nothing and still says it finished.
	if err := run(context.Background(), []byte("{}"), func(float64) {}); err != nil {
		t.Fatal(err)
	}
	f.nextLibraryChange(t)
	f.nextLibraryChange(t)
}

// prepareDivergedLibrary indexes four tracks, then deletes one, rewrites one
// and adds one, so a later pass has something to drop, reread and skip.
func prepareDivergedLibrary(t *testing.T, f *musicFixture) {
	t.Helper()
	f.write(t, "", "keep.flac", flacTrack("Keep"))
	f.write(t, "", "gone.flac", flacTrack("Gone"))
	f.write(t, "", "edit.flac", flacTrack("Edit"))
	f.write(t, musicUSB, "usb.flac", flacTrack("USB"))
	f.handle(eventbus.Event{Kind: eventbus.EventResync})
	if err := f.devices[""].Delete(context.Background(), "gone.flac", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	f.write(t, "", "edit.flac", flacTrack("Edited"))
	f.write(t, musicUSB, "new.flac", flacTrack("New"))
}

// TestMusicRescanJobMatchesAResync runs the job over a library that already
// has rows. It indexes new files, rereads changed ones, drops rows whose
// files are gone and leaves an unchanged file unopened, which is what a
// resync does. Each progress report is the files walked so far over the row
// count from the start of the scan, held below 1.
func TestMusicRescanJobMatchesAResync(t *testing.T) {
	scanned := newMusicFixture(t)
	resynced := newMusicFixture(t)
	prepareDivergedLibrary(t, scanned)
	prepareDivergedLibrary(t, resynced)
	opens := scanned.countOpens(t)

	// Four rows at the start. The walk then sees edit, keep, new and usb,
	// and the handler reports again when each device finishes.
	var progress []float64
	run := scanned.music.rescanHandler().Run
	if err := run(context.Background(), []byte("{}"), func(p float64) { progress = append(progress, p) }); err != nil {
		t.Fatal(err)
	}
	resynced.handle(eventbus.Event{Kind: eventbus.EventResync})

	want := map[string]string{
		":keep.flac":           "Keep",
		":edit.flac":           "Edited",
		musicUSB + ":usb.flac": "USB",
		musicUSB + ":new.flac": "New",
	}
	scanned.wantTitles(t, want)
	resynced.wantTitles(t, want)

	wantProgress := []float64{0.25, 0.5, 0.5, 0.75, 0.99, 0.99}
	if len(progress) != len(wantProgress) {
		t.Fatalf("progress = %v, want %v", progress, wantProgress)
	}
	for i := range wantProgress {
		if progress[i] != wantProgress[i] {
			t.Fatalf("progress = %v, want %v", progress, wantProgress)
		}
	}

	opened := map[string]bool{}
	for serial, counter := range opens {
		for _, p := range counter.opened {
			opened[serial+":"+p] = true
		}
	}
	if !opened[":edit.flac"] || !opened[musicUSB+":new.flac"] || len(opened) != 2 {
		t.Fatalf("opened = %v, want the edited file and the new file", opened)
	}
}

// TestMusicRescanJobCanceled stops at the first device once its context is
// canceled and reports the cancel.
func TestMusicRescanJobCanceled(t *testing.T) {
	f := newMusicFixture(t)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := f.music.rescan(ctx, func(float64) {}); err == nil {
		t.Fatal("rescan with a canceled context succeeded")
	}
}

func TestRescanProgress(t *testing.T) {
	for _, tc := range []struct {
		scanned       int
		total         int64
		done, devices int
		want          float64
	}{
		{scanned: 5, total: 10, want: 0.5},
		{scanned: 20, total: 10, want: 0.99},
		{done: 1, devices: 2, want: 0.5},
		{done: 2, devices: 2, want: 0.99},
		{},
	} {
		if got := rescanProgress(tc.scanned, tc.total, tc.done, tc.devices); got != tc.want {
			t.Errorf("rescanProgress(%d, %d, %d, %d) = %v, want %v", tc.scanned, tc.total, tc.done, tc.devices, got, tc.want)
		}
	}
}

// TestMusicChangesDebounces folds a burst of changes into one event per
// device, and flush publishes at once in place of the waiting one.
func TestMusicChangesDebounces(t *testing.T) {
	bus := eventbus.New()
	events, unsub := bus.Subscribe("test")
	defer unsub()
	changes := newLibraryChanges(bus, eventbus.EventMusicLibraryChanged, 50*time.Millisecond)
	for range 10 {
		changes.changed("")
		changes.changed(musicUSB)
	}
	got := map[string]int{}
	timeout := time.After(300 * time.Millisecond)
collect:
	for {
		select {
		case evt := <-events:
			got[evt.DeviceSerial]++
		case <-timeout:
			break collect
		}
	}
	if got[""] != 1 || got[musicUSB] != 1 || len(got) != 2 {
		t.Fatalf("events per device = %v, want one each", got)
	}

	changes.changed("")
	changes.flush("")
	if evt := <-events; evt.Kind != eventbus.EventMusicLibraryChanged || evt.DeviceSerial != "" {
		t.Fatalf("event = %+v", evt)
	}
	select {
	case evt := <-events:
		t.Fatalf("flush left the waiting change to fire: %+v", evt)
	case <-time.After(150 * time.Millisecond):
	}
}

// TestMusicIndexer_RewritesPlaylistsOnMove verifies that moving an audio file
// or folder updates every user's .m3u8 playlist pointing to it.
func TestMusicIndexer_RewritesPlaylistsOnMove(t *testing.T) {
	f := newMusicFixture(t)
	ctx := context.Background()

	f.write(t, "", "shared/old/track.flac", flacTrack("Song"))
	f.handle(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared/old/track.flac"})

	m3u := "#EXTM3U\n#EXTINF:60,Song\n../../../shared/old/track.flac\n"
	f.write(t, "", "users/alice/Playlists/Mix.m3u8", []byte(m3u))

	if err := f.devices[""].Move(ctx, "shared/old/track.flac", "shared/new/track.flac"); err != nil {
		t.Fatalf("move file: %v", err)
	}
	f.handle(eventbus.Event{Kind: eventbus.EventMove, Path: "shared/old/track.flac", NewPath: "shared/new/track.flac"})

	opened, err := f.devices[""].Open(ctx, "users/alice/Playlists/Mix.m3u8")
	if err != nil {
		t.Fatalf("open playlist: %v", err)
	}
	entries, err := music.ParseM3U8(opened, "users/alice/Playlists")
	_ = opened.Close()
	if err != nil {
		t.Fatalf("ParseM3U8: %v", err)
	}
	if len(entries) != 1 || entries[0].RelPath != "shared/new/track.flac" {
		t.Fatalf("entries after move = %+v, want [shared/new/track.flac]", entries)
	}
}
