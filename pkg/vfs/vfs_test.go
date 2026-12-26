package vfs_test

import (
	"context"
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func makeLocalVFS(t *testing.T, namespaceID string) vfs.VFS {
	t.Helper()
	dir := t.TempDir()
	v, err := vfstest.NewLocalVFS(dir, namespaceID)
	if err != nil {
		t.Fatalf("NewLocalVFS: %v", err)
	}
	return v
}

func makeMemVFS(t *testing.T, namespaceID string) vfs.VFS {
	t.Helper()
	return vfstest.NewMemVFS(namespaceID)
}

type vfsFactory struct {
	name string
	make func(t *testing.T, ns string) vfs.VFS
}

var factories = []vfsFactory{
	{"LocalVFS", makeLocalVFS},
	{"MemVFS", makeMemVFS},
}

func TestWriteAndStat(t *testing.T) {
	t.Parallel()
	for _, f := range factories {
		f := f
		t.Run(f.name, func(t *testing.T) {
			ctx := context.Background()
			v := f.make(t, "test-ns")
			content := "hello vfs"
			if err := v.Write(ctx, "test.txt", strings.NewReader(content), vfs.WriteOptions{}); err != nil {
				t.Fatalf("Write: %v", err)
			}
			fi, err := v.Stat(ctx, "test.txt")
			if err != nil {
				t.Fatalf("Stat: %v", err)
			}
			if fi.Name != "test.txt" {
				t.Errorf("Name = %q, want test.txt", fi.Name)
			}
			if fi.Size != int64(len(content)) {
				t.Errorf("Size = %d, want %d", fi.Size, len(content))
			}
			if fi.IsDir {
				t.Error("IsDir should be false")
			}
			if fi.ContentHash == "" {
				t.Error("ContentHash should be non-empty")
			}
			if fi.Namespace != "test-ns" {
				t.Errorf("Namespace = %q, want test-ns", fi.Namespace)
			}
			if !strings.HasPrefix(fi.MimeType, "text/plain") {
				t.Errorf("MimeType = %q, expected text/plain prefix", fi.MimeType)
			}
		})
	}
}

func TestOpenAndReadContent(t *testing.T) {
	t.Parallel()
	for _, f := range factories {
		f := f
		t.Run(f.name, func(t *testing.T) {
			ctx := context.Background()
			v := f.make(t, "test-ns")
			content := "read me back"
			if err := v.Write(ctx, "read.txt", strings.NewReader(content), vfs.WriteOptions{}); err != nil {
				t.Fatalf("Write: %v", err)
			}
			rc, err := v.Open(ctx, "read.txt")
			if err != nil {
				t.Fatalf("Open: %v", err)
			}
			defer rc.Close()
			got, err := io.ReadAll(rc)
			if err != nil {
				t.Fatalf("ReadAll: %v", err)
			}
			if string(got) != content {
				t.Errorf("content = %q, want %q", got, content)
			}
		})
	}
}

func TestMkdirAll(t *testing.T) {
	t.Parallel()
	for _, f := range factories {
		f := f
		t.Run(f.name, func(t *testing.T) {
			ctx := context.Background()
			v := f.make(t, "test-ns")
			if err := v.MkdirAll(ctx, "a/b/c"); err != nil {
				t.Fatalf("MkdirAll: %v", err)
			}
			fi, err := v.Stat(ctx, "a/b/c")
			if err != nil {
				t.Fatalf("Stat after MkdirAll: %v", err)
			}
			if !fi.IsDir {
				t.Error("expected IsDir=true after MkdirAll")
			}
		})
	}
}

func TestLocalVFSPathTraversal(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	v, err := vfstest.NewLocalVFS(dir, "ns")
	if err != nil {
		t.Fatalf("NewLocalVFS: %v", err)
	}
	ctx := context.Background()
	// Attempt to escape root via ..
	_, err = v.Stat(ctx, "../etc/passwd")
	if !errors.Is(err, vfs.ErrPermissionDenied) {
		t.Errorf("expected ErrPermissionDenied for path traversal, got %v", err)
	}
}

func TestRegistryRegisterGetUnregister(t *testing.T) {
	t.Parallel()
	reg := vfs.NewRegistry()
	ns := vfs.Namespace{ID: "ns1", PluginID: "plugin1", MountPath: "/ns1"}
	impl := vfstest.NewMemVFS("ns1")
	if err := reg.Register(ns, impl); err != nil {
		t.Fatalf("Register: %v", err)
	}
	v, ok := reg.Get("ns1")
	if !ok {
		t.Fatal("Get: not found after Register")
	}
	if v != impl {
		t.Error("Get: returned wrong impl")
	}
	list := reg.List("")
	if len(list) != 1 {
		t.Errorf("List: expected 1, got %d", len(list))
	}
	reg.Unregister("ns1")
	_, ok = reg.Get("ns1")
	if ok {
		t.Error("Get: expected not found after Unregister")
	}
}

func TestMoveFile(t *testing.T) {
	t.Parallel()
	for _, f := range factories {
		f := f
		t.Run(f.name, func(t *testing.T) {
			ctx := context.Background()
			v := f.make(t, "test-ns")
			if err := v.Write(ctx, "src.txt", strings.NewReader("move me"), vfs.WriteOptions{}); err != nil {
				t.Fatalf("Write: %v", err)
			}
			if err := v.Move(ctx, "src.txt", "dst.txt"); err != nil {
				t.Fatalf("Move: %v", err)
			}
			// dst should exist
			rc, err := v.Open(ctx, "dst.txt")
			if err != nil {
				t.Fatalf("Open dst: %v", err)
			}
			got, _ := io.ReadAll(rc)
			rc.Close()
			if string(got) != "move me" {
				t.Errorf("dst content = %q, want \"move me\"", got)
			}
			// src should be gone
			_, err = v.Stat(ctx, "src.txt")
			if !errors.Is(err, vfs.ErrNotFound) {
				t.Errorf("expected ErrNotFound for src after Move, got %v", err)
			}
		})
	}
}

func TestMoveDir(t *testing.T) {
	t.Parallel()
	for _, f := range factories {
		f := f
		t.Run(f.name, func(t *testing.T) {
			ctx := context.Background()
			v := f.make(t, "test-ns")
			if err := v.MkdirAll(ctx, "old/sub"); err != nil {
				t.Fatalf("MkdirAll: %v", err)
			}
			if err := v.Write(ctx, "old/sub/file.txt", strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
				t.Fatalf("Write: %v", err)
			}
			if err := v.Move(ctx, "old", "new"); err != nil {
				t.Fatalf("Move dir: %v", err)
			}
			// File should now be under new/
			_, err := v.Stat(ctx, "new/sub/file.txt")
			if err != nil {
				t.Errorf("expected new/sub/file.txt to exist after dir move: %v", err)
			}
			// Old path should be gone
			_, err = v.Stat(ctx, "old")
			if !errors.Is(err, vfs.ErrNotFound) {
				t.Errorf("expected old dir to be gone after Move, got %v", err)
			}
		})
	}
}

func TestRegistryNamespaceConflict(t *testing.T) {
	t.Parallel()
	reg := vfs.NewRegistry()
	ns := vfs.Namespace{ID: "ns1"}
	impl := vfstest.NewMemVFS("ns1")
	if err := reg.Register(ns, impl); err != nil {
		t.Fatalf("first Register: %v", err)
	}
	err := reg.Register(ns, impl)
	if !errors.Is(err, vfs.ErrNamespaceConflict) {
		t.Errorf("expected ErrNamespaceConflict, got %v", err)
	}
}
