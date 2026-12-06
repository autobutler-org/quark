package photoutil_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// TestListPhotos_AddedSince: Recently added is the library narrowed to the
// last 30 days by the date the Added sort orders by (#4180). A photo added
// today is listed, and one added 31 days ago is not, nor counted in Total.
func TestListPhotos_AddedSince(t *testing.T) {
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	for name, added := range map[string]time.Time{
		"today.jpg":     now,
		"last-week.jpg": now.AddDate(0, 0, -7),
		"old.jpg":       now.AddDate(0, 0, -31),
	} {
		p := filepath.Join(filesDir, name)
		if err := os.WriteFile(p, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, added, added); err != nil {
			t.Fatal(err)
		}
	}
	registry := deviceRegistry(t, storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: "USB-RECENT"}))

	page, err := photoutil.ListPhotos(photoutil.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
		Sort: photoutil.SortAdded, Order: photoutil.OrderDesc, Limit: 50,
		AddedSince: now.AddDate(0, 0, -30),
	})
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, p := range page.Photos {
		got = append(got, p.FileName)
	}
	if page.Total != 2 || len(got) != 2 || got[0] != "today.jpg" || got[1] != "last-week.jpg" {
		t.Fatalf("listed %v (total %d), want [today.jpg last-week.jpg], newest first", got, page.Total)
	}
}
