package vfs_test

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs"
)

func contentHash(content string) string {
	sum := sha256.Sum256([]byte(content))
	return hex.EncodeToString(sum[:])
}

// IfMatch replaces only the content it names. A refusal comes before the
// reader is read and creates neither the file nor its folder.
func TestVFSConformance_WriteIfMatch(t *testing.T) {
	t.Parallel()
	for _, target := range conformanceTargets(t) {
		t.Run(target.name, func(t *testing.T) {
			ctx := context.Background()
			current := readFile(t, target.fs, "top.txt")
			for _, tc := range []struct{ name, path string }{
				{"changed", "top.txt"}, {"missing", "gone.txt"}, {"missing folder", "gone/top.txt"}, {"folder", "sub"},
			} {
				r := strings.NewReader("never read")
				err := target.fs.Write(ctx, tc.path, r, vfs.WriteOptions{IfMatch: contentHash("another copy")})
				if !errors.Is(err, vfs.ErrPreconditionFailed) {
					t.Errorf("%s: got %v, want ErrPreconditionFailed", tc.name, err)
				}
				if r.Len() != len("never read") {
					t.Errorf("%s: a refused write read its reader", tc.name)
				}
			}
			if _, err := target.fs.Stat(ctx, "gone"); !errors.Is(err, vfs.ErrNotFound) {
				t.Errorf("a refused write left its folder: %v", err)
			}
			if got := readFile(t, target.fs, "top.txt"); got != current {
				t.Errorf("a refused write left %q, want %q", got, current)
			}
			if err := target.fs.Write(ctx, "top.txt", strings.NewReader("next"), vfs.WriteOptions{IfMatch: strings.ToUpper(contentHash(current))}); err != nil {
				t.Fatalf("matching write: %v", err)
			}
			if got := readFile(t, target.fs, "top.txt"); got != "next" {
				t.Errorf("content = %q, want the matching write's", got)
			}
		})
	}
}

// swapReader runs swap at the end of its content, after a write's first check
// and before it commits.
type swapReader struct {
	r    io.Reader
	swap func()
}

func (r *swapReader) Read(p []byte) (int, error) {
	n, err := r.r.Read(p)
	if err != nil {
		r.swap()
	}
	return n, err
}

// A file replaced or removed while the new content streams in is refused at
// the commit.
func TestVFSConformance_WriteIfMatchChecksAgainAtCommit(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	for name, swap := range map[string]func(vfs.VFS) error{
		"write":     func(v vfs.VFS) error { return v.Write(ctx, "top.txt", strings.NewReader("theirs"), vfs.WriteOptions{}) },
		"move onto": func(v vfs.VFS) error { return v.Move(ctx, "sub/deep.txt", "top.txt") },
		"move away": func(v vfs.VFS) error { return v.Move(ctx, "top.txt", "moved.txt") },
		"delete":    func(v vfs.VFS) error { return v.Delete(ctx, "top.txt", vfs.DeleteOptions{}) },
	} {
		for _, target := range conformanceTargets(t) {
			if target.name == "MemVFS" {
				continue // Holds its lock while it reads, so nothing can swap.
			}
			t.Run(name+"/"+target.name, func(t *testing.T) {
				base := contentHash(readFile(t, target.fs, "top.txt"))
				r := &swapReader{r: strings.NewReader("mine"), swap: func() {
					if err := swap(target.fs); err != nil {
						t.Errorf("swap: %v", err)
					}
				}}
				if err := target.fs.Write(ctx, "top.txt", r, vfs.WriteOptions{IfMatch: base}); !errors.Is(err, vfs.ErrPreconditionFailed) {
					t.Fatalf("got %v, want ErrPreconditionFailed", err)
				}
				if f, err := target.fs.Open(ctx, "top.txt"); err == nil {
					_ = f.Close()
					if got := readFile(t, target.fs, "top.txt"); got == "mine" {
						t.Error("a refused write replaced the file")
					}
				}
			})
		}
	}
}

// Of the writes racing from one copy exactly one lands.
func TestVFSConformance_WriteIfMatchOneRacerWins(t *testing.T) {
	t.Parallel()
	for _, target := range conformanceTargets(t) {
		t.Run(target.name, func(t *testing.T) {
			ctx := context.Background()
			base := contentHash(readFile(t, target.fs, "top.txt"))
			const racers = 16
			errs := make([]error, racers)
			var wg sync.WaitGroup
			for i := range racers {
				wg.Go(func() {
					errs[i] = target.fs.Write(ctx, "top.txt", strings.NewReader(fmt.Sprintf("racer %d", i)), vfs.WriteOptions{IfMatch: base})
				})
			}
			wg.Wait()
			wins := 0
			for _, err := range errs {
				if err == nil {
					wins++
				} else if !errors.Is(err, vfs.ErrPreconditionFailed) {
					t.Errorf("a losing racer got %v, want ErrPreconditionFailed", err)
				}
			}
			if wins != 1 {
				t.Errorf("%d racers won, want exactly 1", wins)
			}
		})
	}
}

// A finished file moved in honors IfMatch too, and a refusal leaves it where
// it was staged.
func TestVFSConformance_MoveFileInIfMatch(t *testing.T) {
	t.Parallel()
	for _, target := range conformanceTargets(t) {
		mover, ok := target.fs.(vfs.FileMover)
		if !ok {
			continue
		}
		t.Run(target.name, func(t *testing.T) {
			ctx := context.Background()
			dir, err := mover.StagingDir(ctx, "if-match")
			if err != nil {
				t.Fatal(err)
			}
			staged := filepath.Join(dir, "staged")
			if err := os.WriteFile(staged, []byte("next"), 0o600); err != nil {
				t.Fatal(err)
			}
			base := contentHash(readFile(t, target.fs, "top.txt"))
			if err := mover.MoveFileIn(ctx, staged, "top.txt", vfs.WriteOptions{IfMatch: contentHash("another copy")}); !errors.Is(err, vfs.ErrPreconditionFailed) {
				t.Fatalf("got %v, want ErrPreconditionFailed", err)
			}
			if _, err := os.Stat(staged); err != nil {
				t.Errorf("a refused move lost the staged file: %v", err)
			}
			if err := mover.MoveFileIn(ctx, staged, "top.txt", vfs.WriteOptions{IfMatch: base}); err != nil {
				t.Fatalf("matching move: %v", err)
			}
			if got := readFile(t, target.fs, "top.txt"); got != "next" {
				t.Errorf("content = %q, want the moved file's", got)
			}
		})
	}
}
