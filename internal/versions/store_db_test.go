package versions_test

import (
	"bytes"
	"context"
	"fmt"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestStore_ConcurrentSnapshotsAcrossInstancesPreserveHistory(t *testing.T) {
	database := dbtest.NewDB(t)
	root := t.TempDir()
	fsys, err := vfstest.NewLocalVFS(root, "files")
	if err != nil {
		t.Fatalf("NewLocalVFS: %v", err)
	}
	ctx := context.Background()
	if err := fsys.Write(ctx, "notes.qdoc", bytes.NewReader([]byte("initial")), vfs.WriteOptions{}); err != nil {
		t.Fatalf("seed file: %v", err)
	}

	storeA := versions.NewStore(versions.NewStoreParams{Database: database})
	storeB := versions.NewStore(versions.NewStoreParams{Database: database})

	var wg sync.WaitGroup
	errs := make(chan error, 8)
	for i := range 4 {
		wg.Add(2)
		go func(n int) {
			defer wg.Done()
			if err := fsys.Write(ctx, "notes.qdoc", bytes.NewReader([]byte(fmt.Sprintf("a-%d", n))), vfs.WriteOptions{}); err != nil {
				errs <- err
				return
			}
			_, err := storeA.Snapshot(versions.SnapshotParams{
				Ctx: ctx, FS: fsys, Path: "notes.qdoc", Kind: versions.KindNamed, Label: fmt.Sprintf("A-%d", n), AuthorID: 1,
			})
			if err != nil {
				errs <- err
			}
		}(i)
		go func(n int) {
			defer wg.Done()
			if err := fsys.Write(ctx, "notes.qdoc", bytes.NewReader([]byte(fmt.Sprintf("b-%d", n))), vfs.WriteOptions{}); err != nil {
				errs <- err
				return
			}
			_, err := storeB.Snapshot(versions.SnapshotParams{
				Ctx: ctx, FS: fsys, Path: "notes.qdoc", Kind: versions.KindNamed, Label: fmt.Sprintf("B-%d", n), AuthorID: 2,
			})
			if err != nil {
				errs <- err
			}
		}(i)
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Errorf("concurrent snapshot failed: %v", err)
	}

	// Every version listed in the index must open cleanly (none deleted as a stray).
	listed, err := storeA.List(versions.ListParams{Ctx: ctx, FS: fsys, Path: "notes.qdoc"})
	if err != nil {
		t.Fatalf("List: %v", err)
	}
	if len(listed.Versions) == 0 {
		t.Fatal("expected at least one recorded version")
	}
	for _, v := range listed.Versions {
		opened, err := storeB.Open(versions.OpenParams{Ctx: ctx, FS: fsys, Path: "notes.qdoc", ID: v.ID})
		if err != nil {
			t.Errorf("version %s (%s) missing on disk after concurrent commits: %v", v.ID, v.Label, err)
			continue
		}
		_ = opened.File.Close()
	}
}
