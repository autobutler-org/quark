package files_test

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func newSharedDBStores(t *testing.T) (*files.SessionStore, *files.SessionStore, files.Destination, string, *testClock) {
	t.Helper()
	database := dbtest.NewDB(t)
	clock := &testClock{now: time.Date(2026, 12, 17, 12, 0, 0, 0, time.UTC)}
	root := t.TempDir()
	fsys, err := vfstest.NewLocalVFS(root, "files")
	if err != nil {
		t.Fatalf("NewLocalVFS: %v", err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: "files"}, fsys); err != nil {
		t.Fatalf("register files namespace: %v", err)
	}
	stagingDir := filepath.Join(root, storageutil.UploadStagingDirName)
	dest := files.Destination{Registry: registry, EventBus: eventbus.New()}

	a := files.NewSessionStore(files.NewSessionStoreParams{
		Database:   database,
		Registry:   registry,
		StagingDir: stagingDir,
		Now:        clock.Now,
	})
	b := files.NewSessionStore(files.NewSessionStoreParams{
		Database:   database,
		Registry:   registry,
		StagingDir: stagingDir,
		Now:        clock.Now,
	})
	return a, b, dest, root, clock
}

func TestDBSessionStore_ChunkedUploadAcrossInstances(t *testing.T) {
	t.Parallel()
	storeA, storeB, dest, root, clock := newSharedDBStores(t)
	content := bytes.Repeat([]byte("abcdefgh"), 24)
	total := int64(len(content))
	chunk := total / 3

	created, err := storeA.CreateSession(files.CreateSessionParams{
		Destination: dest,
		FileName:    "split.bin",
		TotalSize:   total,
		UserID:      7,
	})
	if err != nil {
		t.Fatalf("CreateSession on A: %v", err)
	}

	// Verify the staging directory is hidden from VFS listings.
	fsys, _ := vfs.FilesFS(dest.Registry, "")
	entries, err := fsys.List(context.Background(), "", nil)
	if err != nil {
		t.Fatalf("VFS List: %v", err)
	}
	for _, e := range entries {
		if e.Name == storageutil.UploadStagingDirName {
			t.Fatalf("VFS listing exposed %s", storageutil.UploadStagingDirName)
		}
	}

	// Alternating chunks: A -> B -> A.
	if _, err := storeA.WriteChunk(files.WriteChunkParams{
		Ctx: context.Background(), Destination: dest, SessionID: created.SessionID, UserID: 7,
		Range: files.ContentRange{Start: 0, End: chunk - 1, Total: total},
		Body:  bytes.NewReader(content[:chunk]),
	}); err != nil {
		t.Fatalf("chunk 0 on A: %v", err)
	}

	// Closing instance A must not disrupt the shared session.
	if err := storeA.Close(); err != nil {
		t.Fatalf("Close on A: %v", err)
	}

	desc, err := storeB.DescribeSession(files.DescribeSessionParams{SessionID: created.SessionID, UserID: 7})
	if err != nil || desc.Offset != chunk {
		t.Fatalf("DescribeSession on B = %+v, %v; want offset %d", desc, err, chunk)
	}

	clock.Advance(3 * time.Second)
	res1, err := storeB.WriteChunk(files.WriteChunkParams{
		Ctx: context.Background(), Destination: dest, SessionID: created.SessionID, UserID: 7,
		Range: files.ContentRange{Start: chunk, End: 2*chunk - 1, Total: total},
		Body:  bytes.NewReader(content[chunk : 2*chunk]),
	})
	if err != nil || !res1.ProgressDue || res1.Offset != 2*chunk {
		t.Fatalf("chunk 1 on B = %+v, %v; want offset %d with ProgressDue", res1, err, 2*chunk)
	}

	// Replayed chunk on A is idempotent.
	replay, err := storeA.WriteChunk(files.WriteChunkParams{
		Ctx: context.Background(), Destination: dest, SessionID: created.SessionID, UserID: 7,
		Range: files.ContentRange{Start: chunk, End: 2*chunk - 1, Total: total},
		Body:  bytes.NewReader(content[chunk : 2*chunk]),
	})
	if err != nil || replay.Offset != 2*chunk {
		t.Fatalf("replayed chunk on A = %+v, %v; want offset %d", replay, err, 2*chunk)
	}

	final, err := storeA.WriteChunk(files.WriteChunkParams{
		Ctx: context.Background(), Destination: dest, SessionID: created.SessionID, UserID: 7,
		Range: files.ContentRange{Start: 2 * chunk, End: total - 1, Total: total},
		Body:  bytes.NewReader(content[2*chunk:]),
	})
	if err != nil || !final.Complete || final.Path != "split.bin" || !final.Created {
		t.Fatalf("final chunk on A = %+v, %v", final, err)
	}

	got, err := os.ReadFile(filepath.Join(root, "split.bin"))
	if err != nil || !bytes.Equal(got, content) {
		t.Fatalf("committed file mismatch: err=%v len=%d", err, len(got))
	}
	if left := stagedCount(t, storeA.StagingDir()); left != 0 {
		t.Fatalf("left %d staged files behind after commit", left)
	}

	// Both instances see the completed session in Finished.
	listed := storeB.ListSessions(files.ListSessionsParams{UserID: 7})
	if len(listed.Active) != 0 || len(listed.Finished) != 1 || listed.Finished[0].SessionID != created.SessionID || listed.Finished[0].State != files.SessionCompleted {
		t.Fatalf("ListSessions on B = %+v", listed)
	}
}

func TestDBSessionStore_CapsEnforcedAcrossInstances(t *testing.T) {
	t.Parallel()
	storeA, storeB, dest, _, _ := newSharedDBStores(t)
	half := files.MaxSessionsPerUser / 2
	var ids []string
	for i := range half {
		resA, err := storeA.CreateSession(files.CreateSessionParams{
			Destination: dest, FileName: fmt.Sprintf("a-%d.bin", i), TotalSize: 16, UserID: 11,
		})
		if err != nil {
			t.Fatalf("A session %d: %v", i, err)
		}
		resB, err := storeB.CreateSession(files.CreateSessionParams{
			Destination: dest, FileName: fmt.Sprintf("b-%d.bin", i), TotalSize: 16, UserID: 11,
		})
		if err != nil {
			t.Fatalf("B session %d: %v", i, err)
		}
		ids = append(ids, resA.SessionID, resB.SessionID)
	}
	if _, err := storeA.CreateSession(files.CreateSessionParams{
		Destination: dest, FileName: "overflow.bin", TotalSize: 16, UserID: 11,
	}); !errors.Is(err, files.ErrTooManySessions) {
		t.Fatalf("33rd session across A+B = %v, want ErrTooManySessions", err)
	}
	if got := stagedCount(t, storeA.StagingDir()); got != files.MaxSessionsPerUser {
		t.Fatalf("staged count = %d, want %d", got, files.MaxSessionsPerUser)
	}

	// Canceling on B frees a slot for A.
	if err := storeB.DeleteSession(files.DeleteSessionParams{SessionID: ids[0], UserID: 11}); err != nil {
		t.Fatalf("DeleteSession on B: %v", err)
	}
	if _, err := storeA.CreateSession(files.CreateSessionParams{
		Destination: dest, FileName: "freed.bin", TotalSize: 16, UserID: 11,
	}); err != nil {
		t.Fatalf("CreateSession on A after delete on B: %v", err)
	}
}

func TestDBSessionStore_SweepReapsOnlyOrphanedAndExpiredFiles(t *testing.T) {
	t.Parallel()
	storeA, storeB, dest, _, clock := newSharedDBStores(t)

	live, err := storeA.CreateSession(files.CreateSessionParams{
		Destination: dest, FileName: "live.bin", TotalSize: 16, UserID: 1,
	})
	if err != nil {
		t.Fatalf("CreateSession live: %v", err)
	}

	// Plant an old orphan .part file that is not in upload_sessions.
	orphan := filepath.Join(storeA.StagingDir(), "upload-orphan-old.part")
	if err := os.WriteFile(orphan, []byte("stray"), 0o600); err != nil {
		t.Fatalf("write orphan: %v", err)
	}
	oldTime := clock.Now().Add(-2 * files.DefaultSessionTTL)
	if err := os.Chtimes(orphan, oldTime, oldTime); err != nil {
		t.Fatalf("chtimes orphan: %v", err)
	}

	// Sweeping on B before live expires removes only the orphan, leaving live intact.
	res := storeB.Sweep(clock.Now())
	if res.Expired != 0 {
		t.Fatalf("Sweep expired = %d, want 0", res.Expired)
	}
	if _, err := os.Stat(orphan); !os.IsNotExist(err) {
		t.Fatalf("orphan file survived sweep: %v", err)
	}
	if _, err := storeB.DescribeSession(files.DescribeSessionParams{SessionID: live.SessionID, UserID: 1}); err != nil {
		t.Fatalf("live session lost during sweep: %v", err)
	}

	// Advancing past TTL and sweeping expires live and deletes its staged file.
	clock.Advance(files.DefaultSessionTTL + time.Minute)
	res = storeB.Sweep(clock.Now())
	if res.Expired != 1 {
		t.Fatalf("Sweep after TTL expired = %d, want 1", res.Expired)
	}
	if got := stagedCount(t, storeA.StagingDir()); got != 0 {
		t.Fatalf("staged files left after expiry sweep = %d, want 0", got)
	}
}

func TestDBSessionStore_ListReportsCommittingAndFinishedOrder(t *testing.T) {
	t.Parallel()
	storeA, storeB, dest, root, _ := newSharedDBStores(t)
	if err := os.WriteFile(filepath.Join(root, "doc.qdoc"), []byte("v1"), 0o644); err != nil {
		t.Fatalf("seed: %v", err)
	}
	content := []byte("v2-updated")
	total := int64(len(content))
	created, err := storeA.CreateSession(files.CreateSessionParams{
		Destination: dest, FileName: "doc.qdoc", TotalSize: total, Overwrite: true, UserID: 3,
	})
	if err != nil {
		t.Fatalf("CreateSession: %v", err)
	}

	var during files.ListSessionsResult
	if _, err := storeB.WriteChunk(files.WriteChunkParams{
		Ctx: context.Background(), Destination: dest, SessionID: created.SessionID, UserID: 3,
		Range: files.ContentRange{Start: 0, End: total - 1, Total: total},
		Body:  bytes.NewReader(content),
		BeforeOverwrite: func(string) func() {
			during = storeA.ListSessions(files.ListSessionsParams{UserID: 3})
			return func() {}
		},
	}); err != nil {
		t.Fatalf("WriteChunk: %v", err)
	}
	if len(during.Active) != 1 || during.Active[0].State != files.SessionCommitting || during.Active[0].Offset != total {
		t.Fatalf("ListSessions during commit on A = %+v, want committing at offset %d", during.Active, total)
	}

	// Verify concurrent chunk writes on different sessions don't interfere.
	var wg sync.WaitGroup
	for i := range 4 {
		wg.Add(1)
		go func(n int) {
			defer wg.Done()
			c, err := storeA.CreateSession(files.CreateSessionParams{
				Destination: dest, FileName: fmt.Sprintf("par-%d.bin", n), TotalSize: 8, UserID: 4,
			})
			if err != nil {
				t.Errorf("create %d: %v", n, err)
				return
			}
			if _, err := storeB.WriteChunk(files.WriteChunkParams{
				Ctx: context.Background(), Destination: dest, SessionID: c.SessionID, UserID: 4,
				Range: files.ContentRange{Start: 0, End: 7, Total: 8},
				Body:  bytes.NewReader([]byte("12345678")),
			}); err != nil {
				t.Errorf("commit %d: %v", n, err)
			}
		}(i)
	}
	wg.Wait()
}

// The base a session names (#5576) is in its row, so the instance that takes
// the last chunk keeps the old copy, or refuses, whoever opened the session.
func TestDBSessionStore_BaseIsHonoredByAnotherInstance(t *testing.T) {
	t.Parallel()
	storeA, storeB, dest, root, _ := newSharedDBStores(t)
	fsys, err := vfs.FilesFS(dest.Registry, "")
	if err != nil {
		t.Fatal(err)
	}
	history := versions.NewStore(versions.NewStoreParams{})
	keep := func(p, base string) (func(), error) {
		return history.KeepReplaced(versions.KeepReplacedParams{Ctx: context.Background(), FS: fsys, Path: p, SHA256: base, AuthorID: 7})
	}
	full := filepath.Join(root, "tax.pdf")
	replace := func(t *testing.T, base, content, meanwhile string, hook files.KeepReplacedFunc) error {
		t.Helper()
		if err := os.WriteFile(full, []byte(base), 0o644); err != nil {
			t.Fatal(err)
		}
		created, err := storeA.CreateSession(files.CreateSessionParams{
			Destination: dest, FileName: "tax.pdf", TotalSize: int64(len(content)), UserID: 7,
			Overwrite: true, BaseSHA256: sha256Hex([]byte(base)),
		})
		if err != nil {
			t.Fatalf("CreateSession on A: %v", err)
		}
		if meanwhile != "" {
			if err := os.WriteFile(full, []byte(meanwhile), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		_, err = storeB.WriteChunk(files.WriteChunkParams{
			Ctx: context.Background(), Destination: dest, SessionID: created.SessionID, UserID: 7,
			Range: files.ContentRange{Start: 0, End: int64(len(content)) - 1, Total: int64(len(content))},
			Body:  bytes.NewReader([]byte(content)), KeepReplaced: hook,
		})
		return err
	}

	if err := replace(t, "one", "two!", "", keep); err != nil {
		t.Fatalf("last chunk on B: %v", err)
	}
	expectContent(t, full, "two!")
	if got := savedVersions(t, full); len(got) != 1 || got[0] != "one" {
		t.Fatalf("versions = %q, want the replaced copy", got)
	}

	if err := replace(t, "three", "four", "edited", keep); !errors.Is(err, vfs.ErrPreconditionFailed) {
		t.Fatalf("last chunk over a changed file = %v, want ErrPreconditionFailed", err)
	}
	expectContent(t, full, "edited")

	// Nothing to keep the old copy with: nothing is replaced.
	if err := replace(t, "five", "six", "", nil); !errors.Is(err, versions.ErrNotKept) {
		t.Fatalf("last chunk without a version hook = %v, want ErrNotKept", err)
	}
	expectContent(t, full, "five")
}
