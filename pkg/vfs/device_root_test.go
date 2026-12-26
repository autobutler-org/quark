package vfs_test

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// cardRegistry is a registry synced over an internal drive and one USB card
// with serial "CARD", whose volume holds DCIM/100CANON/IMG_0001.JPG.
func cardRegistry(t *testing.T) (vfs.Registry, deviceMount) {
	t.Helper()
	internal, card := newDeviceMount(t), newDeviceMount(t)
	photoDir := filepath.Join(card.mountPoint, "DCIM", "100CANON")
	if err := os.MkdirAll(photoDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(photoDir, "IMG_0001.JPG"), []byte("jpeg"), 0o644); err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(newDevicesDetector(internal.device(""), card.device("CARD")))
	registry := vfs.NewRegistry()
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc}); err != nil {
		t.Fatal(err)
	}
	return registry, card
}

func TestDeviceRootReadsTheWholeVolume(t *testing.T) {
	t.Parallel()
	registry, _ := cardRegistry(t)
	ctx := context.Background()
	root, err := vfs.DeviceRootFS(registry, "CARD")
	if err != nil {
		t.Fatal(err)
	}

	info, err := root.Stat(ctx, "DCIM")
	if err != nil || !info.IsDir {
		t.Fatalf("Stat(DCIM) = %+v, %v; want the card's DCIM folder", info, err)
	}
	var walked []string
	if err := vfs.Walk(ctx, root, "DCIM", func(fi vfs.FileInfo) error {
		walked = append(walked, fi.Path)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if strings.Join(walked, ",") != "DCIM/100CANON,DCIM/100CANON/IMG_0001.JPG" {
		t.Errorf("walk = %v", walked)
	}
	f, err := root.Open(ctx, "DCIM/100CANON/IMG_0001.JPG")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if b, _ := io.ReadAll(f); string(b) != "jpeg" {
		t.Errorf("read %q", b)
	}

	top, err := root.List(ctx, "", nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, fi := range top {
		if fi.Path == "DCIM/100CANON" {
			t.Error("a single-level List descended into DCIM")
		}
	}
}

func TestDeviceRootNeverWrites(t *testing.T) {
	t.Parallel()
	registry, card := cardRegistry(t)
	ctx := context.Background()
	root, err := vfs.DeviceRootFS(registry, "CARD")
	if err != nil {
		t.Fatal(err)
	}
	for name, err := range map[string]error{
		"Write":    root.Write(ctx, "DCIM/new.jpg", strings.NewReader("x"), vfs.WriteOptions{}),
		"Delete":   root.Delete(ctx, "DCIM/100CANON/IMG_0001.JPG", vfs.DeleteOptions{}),
		"MkdirAll": root.MkdirAll(ctx, "DCIM/new"),
		"Move":     root.Move(ctx, "DCIM/100CANON/IMG_0001.JPG", "moved.jpg"),
		"Copy":     root.Copy(ctx, "DCIM/100CANON/IMG_0001.JPG", "copy.jpg", vfs.CopyOptions{}),
	} {
		if !errors.Is(err, vfs.ErrPermissionDenied) {
			t.Errorf("%s = %v, want ErrPermissionDenied", name, err)
		}
	}
	if _, err := os.Stat(filepath.Join(card.mountPoint, "DCIM", "100CANON", "IMG_0001.JPG")); err != nil {
		t.Errorf("the card's photo is gone: %v", err)
	}
	if _, err := root.Stat(ctx, "../outside"); !errors.Is(err, vfs.ErrPermissionDenied) {
		t.Errorf("Stat above the volume = %v, want ErrPermissionDenied", err)
	}
}

func TestDeviceRootFSHasNoInternalDrive(t *testing.T) {
	t.Parallel()
	registry, _ := cardRegistry(t)
	if _, err := vfs.DeviceRootFS(registry, ""); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("DeviceRootFS(\"\") = %v, want ErrNotFound", err)
	}
	if _, err := vfs.DeviceRootFS(registry, "GONE"); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("DeviceRootFS(GONE) = %v, want ErrNotFound", err)
	}
}
